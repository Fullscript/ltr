# frozen_string_literal: true

# Trains an XGBoost ranking model from the config features and hyperparameters.

class Ltr::Train::XgbTrainer
  extend Ltr::Callable

  MAXIMIZED_EVAL_METRICS = %w[auc aucpr map ndcg pre recall].freeze
  RANKING_OBJECTIVE_PREFIX = "rank:"
  DEFAULT_N_ESTIMATORS = 100
  BOOSTER_SETTINGS = ObjectSpace::WeakKeyMap.new
  private_constant :BOOSTER_SETTINGS

  class InvalidPositionBiasError < StandardError; end

  # Trains an XGBoost booster on `dtrain`, using `deval` as the eval set.
  # `hyperparameters` needs symbol keys. It reads `:n_estimators` (100 rounds when missing, with a warning), `:early_stopping_rounds`, `:eval_metric`, `:objective` and `:verbose_eval`.
  # A truthy `:verbose_eval` logs an eval line to `Ltr.config.logger` every that many rounds (`true` is every round).
  # Stops early only when `early_stopping_rounds` is set. Adds `nthread` to the hyperparameters when it is given.
  def self.train_model(dtrain, deval, hyperparameters, seed:, nthread: nil)
    hyperparameters = hyperparameters.merge(seed: seed)
    hyperparameters = hyperparameters.merge(nthread: nthread) if nthread
    Ltr.config.logger.info("Starting model training with hyperparameters: #{hyperparameters}")
    if hyperparameters[:n_estimators].nil?
      Ltr.config.logger.warn("n_estimators is missing, so the model trains #{DEFAULT_N_ESTIMATORS} rounds.")
    end

    XGBoost.train(
      hyperparameters,
      dtrain,
      num_boost_round: hyperparameters[:n_estimators] || DEFAULT_N_ESTIMATORS,
      evals: [[deval, "eval"]],
      early_stopping_rounds: hyperparameters[:early_stopping_rounds] || nil,
      maximize: maximized_eval_metric?(hyperparameters[:eval_metric], hyperparameters[:objective]),
      verbose_eval: false,
      callbacks: hyperparameters[:verbose_eval] ? [Ltr::Train::EvalLogger.new(hyperparameters[:verbose_eval])] : []
    )
  end

  # Predicts with the rounds up to the best round that early stopping found.
  # Predicts with every tree when the model has no `best_iteration`, which is the case without early stopping.
  # `ntree_limit` counts trees, so the rounds are multiplied by `num_parallel_tree`.
  def self.predict(model, dmatrix)
    settings = booster_settings(model)
    best_iteration = model.best_iteration
    return model.predict(dmatrix) if best_iteration.nil?

    model.predict(dmatrix, ntree_limit: (best_iteration + 1) * settings.fetch(:num_parallel_tree))
  end

  # Returns the cached settings read from the booster's saved config. Raises `InvalidPositionBiasError` for non-finite position bias.
  def self.booster_settings(model)
    BOOSTER_SETTINGS[model] ||= read_booster_settings(model)
  end

  def self.read_booster_settings(model)
    learner = JSON.parse(model.save_config, allow_nan: true).fetch("learner", {})
    objective = learner.fetch("objective", {})
    %w[ti+ tj-].each do |key|
      next if Array(objective[key]).all?(&:finite?)

      raise InvalidPositionBiasError, "XGBoost booster has non-finite position bias in #{key}"
    end

    {
      num_parallel_tree: learner.dig("gradient_booster", "gbtree_model_param", "num_parallel_tree").to_i,
      ndcg_exp_gain: objective.dig("lambdarank_param", "ndcg_exp_gain") != "0",
    }.freeze
  end
  private_class_method :read_booster_settings

  # Returns true when `eval_metric` is in `MAXIMIZED_EVAL_METRICS`. A `@k` cutoff and a `-` suffix are ignored.
  # With no eval metric it returns true for any objective that starts with `rank:`, and false otherwise.
  def self.maximized_eval_metric?(eval_metric, objective = nil)
    if eval_metric.present?
      return MAXIMIZED_EVAL_METRICS.include?(eval_metric.to_s[/\A[^@]*/].delete_suffix("-"))
    end

    objective.to_s.start_with?(RANKING_OBJECTIVE_PREFIX)
  end

  def initialize(config, df: nil)
    @config = config
    @df = df
  end

  # Loads the dataset when none was passed. When SSM is enabled, loads features from SSM and applies SSM hyperparameters only for searched keys.
  # Features missing from the dataframe are dropped. Raises `ArgumentError` when SSM is enabled but has no features or hyperparameters.
  # Trains on the train split, with the early stopping split as the eval set.
  # When `early_stopping_rounds` is set and the best round is before the last round, trains again for `best_iteration + 1` rounds with early stopping off, so the returned booster holds no rounds past the best one.
  # The second run is at most `early_stopping_rounds` rounds shorter than the first, so this final training takes close to twice as long.
  # Raises `ArgumentError` naming each feature whose name has `[`, `]` or `<`, which XGBoost rejects.
  # Returns the booster.
  def call
    df = @df || Ltr::Data::DatasetLoader.load(config)
    logger.info("Dataset loaded. Rows: #{df.length}, Columns: #{df.keys.length}")

    logger.info("Loading features and hyperparameters...")
    features, hyperparameters = load_features_and_hyperparameters

    logger.info("Filtering features based on dataset availability...")
    features = Ltr::Train::Utils.filter_features(df, features, "training")
    logger.info("Final feature set: #{features}")

    early_stopping_split = Ltr::Data::Splits.early_stopping_in(df, config)

    dtrain, deval = build_dmatrices(df, features, early_stopping_split)

    booster = train_model(dtrain, deval, hyperparameters)
    final_booster = retrain_to_best_round(booster, dtrain, deval, hyperparameters)
    self.class.booster_settings(final_booster)
    logger.info("XGBoost training completed successfully")
    final_booster
  end

  private

    attr_reader :config, :df

    def load_features_and_hyperparameters
      features, hyperparameters = config.ssm_enabled? ? features_and_hyperparameters_from_ssm : features_and_hyperparameters_from_config
      [features, Ltr::Optimize::BaseHyperparameters.prepare(hyperparameters)]
    end

    def features_and_hyperparameters_from_ssm
      ssm_result = load_from_ssm
      features = ssm_result[:all_features]
      hyperparameters = ssm_result[:hyperparameters]

      raise ArgumentError, "SSM is enabled but all_features not found in SSM" if features.nil?
      raise ArgumentError, "SSM is enabled but hyperparameters not found in SSM" if hyperparameters.nil?

      logger.info("Successfully loaded from SSM: #{features.length} features")
      [features, Ltr::Ssm::HyperparameterOverrides.merge(config, hyperparameters)]
    end

    def load_from_ssm
      Ltr::Ssm::Loader.call(
        config,
        load_all_features: true,
        load_hyperparameters: true
      )
    end

    def features_and_hyperparameters_from_config
      features = config.all_features
      hyperparameters = config.hyperparameters
      logger.info("Loaded from config: #{features.length} features, #{hyperparameters.keys.length} hyperparameters")
      [features, hyperparameters]
    end

    def build_dmatrices(df, features, early_stopping_split)
      logger.info("Creating train and #{early_stopping_split} DMatrix objects...")
      dtrain = Ltr::Data::Dataframe.dmatrix_from_dataframe(df, features, split: Ltr::Data::Splits::TRAIN)
      deval = Ltr::Data::Dataframe.dmatrix_from_dataframe(df, features, split: early_stopping_split)
      logger.info("DMatrix creation completed. Training samples: #{dtrain.num_row}, " \
        "#{early_stopping_split} samples: #{deval.num_row}")
      [dtrain, deval]
    end

    def train_model(dtrain, deval, hyperparameters)
      self.class.train_model(dtrain, deval, hyperparameters, seed: config.seed, nthread: config.nthread)
    end

    def retrain_to_best_round(booster, dtrain, deval, hyperparameters)
      best_iteration = booster.best_iteration
      return booster if best_iteration.nil? || best_iteration + 1 == booster.num_boosted_rounds

      logger.info("Best round is #{best_iteration}. Training again for #{best_iteration + 1} rounds, down from #{booster.num_boosted_rounds}.")
      train_model(dtrain, deval, hyperparameters.except(:early_stopping_rounds).merge(n_estimators: best_iteration + 1))
    end

    def logger
      Ltr.config.logger
    end
end
