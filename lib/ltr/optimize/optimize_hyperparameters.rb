# frozen_string_literal: true

# Searches for the best XGBoost hyperparameters with the Bayesian optimizer.

class Ltr::Optimize::OptimizeHyperparameters
  extend Ltr::Callable

  REQUIRED_CONFIG_KEYS = %i[hyperparameters optimization].freeze

  DEFAULT_ITERATIONS = 50
  DEFAULT_N_INIT = 5

  def self.optimizer_options(optimization)
    base_options = {
      iterations: optimization.fetch("iterations", DEFAULT_ITERATIONS),
      n_init: optimization.fetch("n_init", DEFAULT_N_INIT),
    }
    config_options = (optimization["bayesian_optimizer"] || {}).transform_keys(&:to_sym).slice(*Ltr::Optimize::BayesianOptimizer::DEFAULT_CONFIG.keys)
    config_options.merge(base_options)
  end

  # Raises `ArgumentError` when `dataset` is not an `OptimizationDataset` or none of `features` are in the dataframe.
  def initialize(dataset, config, features:)
    raise ArgumentError, "dataset must be an OptimizationDataset" unless dataset.is_a?(Ltr::Optimize::OptimizationDataset)

    validate_config!(config)

    @df = dataset.df
    @split_cache = dataset.split_cache
    @early_stopping_split = dataset.early_stopping_split
    @optimization_split = dataset.optimization_split
    @config = config
    @base_hyperparameters = Ltr::Optimize::BaseHyperparameters.prepare(config.hyperparameters).except(:seed).freeze
    @features = get_features_to_optimize(features).freeze
    raise ArgumentError, "features must not be empty" if @features.empty?

    read_optimization_settings(config.optimization)
    @nthread = config.nthread
    @evaluation_cache = build_evaluation_cache
  end

  # Runs the Bayesian search and returns the base hyperparameters merged with the best sampled values.
  # A nil base value is unset. Omitting it lets the result be saved to YAML.
  # The keys are symbols. The metric is maximized by minimizing its negative.
  # `iterations` and `n_init` default to 50 and 5. The seed is the top-level `seed`.
  def call
    validate_inputs!
    optimize_hyperparameters
  end

  private

    attr_reader :df, :config, :base_hyperparameters, :features,
      :hyperparameter_search_space, :metric_to_optimize, :evaluation_cache,
      :split_cache, :nthread, :early_stopping_split, :optimization_split

    def validate_config!(config)
      raise ArgumentError, "config cannot be nil" unless config

      missing_keys = REQUIRED_CONFIG_KEYS.reject do |key|
        config.respond_to?(key) && !config.public_send(key).nil?
      end
      raise ArgumentError, "config missing required keys: #{missing_keys.join(", ")}" if missing_keys.any?
    end

    def get_features_to_optimize(features)
      features_to_optimize = features.dup
      missing_features = features_to_optimize - df.names
      if missing_features.any?
        logger.warn("The following features are not in the dataframe: #{missing_features}")
      end
      available_features = features_to_optimize - missing_features
      logger.info("Features available for optimization: #{available_features.size} out of #{features_to_optimize.size}")
      available_features
    end

    def read_optimization_settings(optimization)
      @hyperparameter_search_space = optimization.fetch("hyperparameter_search_space")
      @metric_to_optimize = config.metric_to_optimize
    end

    def build_evaluation_cache
      logger.info("Scoring hyperparameter trials on the '#{optimization_split}' split")

      Ltr::Train::EvaluationCache.for_metric(
        df,
        split: optimization_split,
        config: config,
        metric: metric_to_optimize,
        split_cache: split_cache
      )
    end

    def validate_inputs!
      logger.info("Validating hyperparameter optimization inputs...")
      raise ArgumentError, "base_hyperparameters must be a hash" unless base_hyperparameters.is_a?(Hash)
      raise ArgumentError, "features must be an array of strings" unless features.is_a?(Array) && features.all? { |feature| feature.is_a?(String) }
      Ltr::Metrics::MetricScores.validate_spec!(metric_to_optimize, "optimization.metric_to_optimize")
      Ltr::Optimize::SearchSpace.validate!(hyperparameter_search_space, "optimization.hyperparameter_search_space")

      logger.info("Hyperparameter optimization inputs validated successfully")
    end

    def optimize_hyperparameters
      dtrain, deval = build_dmatrices

      result = Ltr::Optimize::BayesianOptimizer.call(
        objective: define_objective_function(dtrain, deval),
        param_space: format_search_space,
        **get_optimizer_options
      )

      optimized_hyperparameters = base_hyperparameters.merge(sampled_hyperparameters(result))

      logger.info("Final optimized hyperparameters: #{optimized_hyperparameters}")
      optimized_hyperparameters
    end

    def build_dmatrices
      logger.info("Creating train and #{early_stopping_split} DMatrix objects...")
      dtrain = split_cache.dmatrix(Ltr::Data::Splits::TRAIN, features)
      deval = split_cache.dmatrix(early_stopping_split, features)
      logger.info("DMatrix creation completed. Training samples: #{dtrain.num_row}, " \
        "#{early_stopping_split} samples: #{deval.num_row}")
      [dtrain, deval]
    end

    def define_objective_function(dtrain, deval)
      ->(sampled_params) do
        sampled_params_sym = sampled_params.transform_keys(&:to_sym)
        candidate_params = base_hyperparameters.merge(sampled_params_sym)
        score = evaluate_hyperparameters(candidate_params, dtrain, deval)
        # The Bayesian optimizer minimizes, but the metric is higher-is-better.
        -score
      rescue Ltr::Train::XgbTrainer::InvalidPositionBiasError => error
        raise Ltr::Optimize::BayesianOptimizer::RejectedTrial, error.message
      end
    end

    def evaluate_hyperparameters(hyperparameters, dtrain, deval)
      eval_params = hyperparameters.dup
      eval_params[:verbose_eval] = false

      model = Ltr::Train::XgbTrainer.train_model(dtrain, deval, eval_params, seed: config.seed, nthread:)
      @evaluation_cache.evaluate_metric(model, features, metric_to_optimize)
    end

    def format_search_space
      hyperparameter_search_space.transform_values do |bounds|
        { min: bounds["min"], max: bounds["max"] }
      end
    end

    def get_optimizer_options
      merged_options = self.class.optimizer_options(config.optimization).merge(seed: config.seed)

      logger.info("Optimizer options: #{merged_options}")
      merged_options
    end

    def sampled_hyperparameters(result)
      result[:best_parameters].transform_keys(&:to_sym)
    end

    def logger
      Ltr.config.logger
    end
end
