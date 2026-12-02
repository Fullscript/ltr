# frozen_string_literal: true

# Evaluates a trained model on a split and returns the metrics.

class Ltr::Train::XgbEvaluator
  extend Ltr::Callable

  # Returns the metrics hash. Builds an evaluation cache when none is passed.
  # It uses `features` as given and does not filter them against the dataframe.
  def self.evaluate_model(model, df, features, config, evaluation_cache: nil)
    new(config, model, df: df).evaluate_model(model, df, features, evaluation_cache: evaluation_cache)
  end

  def initialize(config, model, df: nil, split: nil)
    @config = config
    @model = model
    @df = df
    @split = split
    @metrics_list = config.evaluation["metrics"]
  end

  # Scores the model on the split and returns the metrics hash.
  # The split is the `split:` argument, else `evaluation.split`. `Ltr::Data::Splits.resolve` falls back to the test split.
  # The features come from the model, else from SSM when enabled, else from the config. Those missing from the dataframe are dropped.
  # Only a dataset loaded here is checked for the required columns and evaluation settings.
  def call
    df = @df || load_df
    features = load_features(df)
    split = evaluation_split(df)
    evaluation_cache = Ltr::Train::EvaluationCache.new(df, split:, config:)
    metrics = evaluation_cache.evaluate(model, features)
    logger.info("Model evaluation completed on the '#{split}' split. Final metrics: #{metrics}")

    metrics
  end

  # Scores a model on the given features, using the passed evaluation cache or a new one. Returns the metrics hash.
  # A passed cache keeps its own split. `df` is used only to build a new cache.
  def evaluate_model(model, df, features, evaluation_cache: nil)
    cache = evaluation_cache ||
      Ltr::Train::EvaluationCache.new(df, split: evaluation_split(df), config:)
    cache.evaluate(model, features)
  end

  private

    attr_reader :config, :model, :metrics_list

    def load_df
      df = Ltr::Data::DatasetLoader.load(config)
      logger.info("Dataset loaded. Rows: #{df.length}, Columns: #{df.keys.length}")
      validate_inputs!
      df
    end

    def validate_inputs!
      raise ArgumentError, "Missing 'metrics' in config.evaluation" unless config.evaluation.key?("metrics")
      unless config.evaluation.key?("min_relevance_grade") || config.evaluation.key?("min_relevance_percentile")
        raise ArgumentError, "Missing 'min_relevance_grade' or 'min_relevance_percentile' in config.evaluation"
      end
    end

    def load_features(df)
      all_features = model.feature_names

      if all_features.present?
        logger.info("Loaded #{all_features.length} features from model")
      elsif config.ssm_enabled?
        ssm_result = load_from_ssm
        all_features = ssm_result[:all_features]
        raise ArgumentError, "SSM is enabled but all_features not found in SSM" if all_features.nil?

        logger.info("Successfully loaded #{all_features.length} features from SSM (model had no feature names)")
      else
        all_features = config.all_features
        logger.info("Loaded #{all_features.length} features from config (model had no feature names)")
      end

      Ltr::Train::Utils.filter_features(df, all_features, "evaluation")
    end

    def load_from_ssm
      Ltr::Ssm::Loader.call(
        config,
        load_all_features: true
      )
    end

    def evaluation_split(df)
      Ltr::Data::Splits.resolve(df, @split || config.evaluation_split, role: Ltr::Data::Splits::EVALUATION_ROLE)
    end

    def logger
      Ltr.config.logger
    end
end
