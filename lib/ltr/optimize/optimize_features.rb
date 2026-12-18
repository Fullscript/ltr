# frozen_string_literal: true

# Selects the best feature set with the configured feature selection strategy.

class Ltr::Optimize::OptimizeFeatures
  extend Ltr::Callable

  # Raises `ArgumentError` when `dataset` is not an `OptimizationDataset`.
  def initialize(dataset, config)
    raise ArgumentError, "dataset must be an OptimizationDataset" unless dataset.is_a?(Ltr::Optimize::OptimizationDataset)

    @dataset = dataset
    @df = dataset.df
    @split_cache = dataset.split_cache
    @optimization_split = dataset.optimization_split
    @config = config
    @hyperparameters = config.hyperparameters
    @complexity_penalty = config.optimization["complexity_penalty"] || 0
    @search_time_features = config.optimization["search_time_features"] || []
    @feature_store_features = config.optimization["feature_store_features"] || []
    @metric_to_optimize = config.metric_to_optimize
    @min_features = config.optimization["min_features"] || 1
    @strategy_name = config.optimization.dig("feature_selection", "strategy")
    @nthread = config.nthread
  end

  # Returns a hash with `:search_time_features` and `:feature_store_features` holding the selected features.
  # Derived features go in the search time list.
  # Features that are not in the dataframe are left out and logged.
  # It trains with `verbose_eval: false` on a copy of the hyperparameters. The config's hash is not changed.
  # Raises `ArgumentError` for invalid settings, or when the features do not outnumber `min_features`.
  # Raises `Ltr::ConfigurationError` for an unknown `optimization.feature_selection.strategy`.
  def call
    validate_inputs!
    select_features
  end

  private

    attr_reader :dataset, :df, :hyperparameters, :metric_to_optimize, :complexity_penalty, :min_features, :search_time_features, :feature_store_features, :config, :split_cache, :nthread, :strategy_name, :optimization_split

    def validate_inputs!
      logger.info("Validating feature optimization inputs...")
      raise ArgumentError, "hyperparameters must be a hash" unless hyperparameters.is_a?(Hash)
      raise ArgumentError, "search_time_features must be an array of strings" unless search_time_features.is_a?(Array) && search_time_features.all? { |feature| feature.is_a?(String) }
      raise ArgumentError, "feature_store_features must be an array of strings" unless feature_store_features.is_a?(Array) && feature_store_features.all? { |feature| feature.is_a?(String) }
      raise ArgumentError, "total features must be larger than min_features" if all_features.size <= min_features
      raise ArgumentError, "metric_to_optimize must be specified" if metric_to_optimize.nil? || metric_to_optimize.empty?

      logger.info("Feature optimization inputs validated successfully")
    end

    def all_features
      search_time_features + derived_feature_names + feature_store_features
    end

    def derived_feature_names
      Ltr::Features::FeatureEngineering.derived_feature_names(search_time_features, config.feature_engineering)
    end

    def select_features
      @hyperparameters = Ltr::Optimize::BaseHyperparameters.prepare(@hyperparameters).merge(verbose_eval: false)
      logger.info("Scoring feature subsets on the '#{optimization_split}' split")

      features = get_features_to_optimize
      logger.info("Optimizing for: #{metric_to_optimize} (with complexity penalty: #{complexity_penalty})")
      separate_optimized_features(strategy.call(features))
    end

    def get_features_to_optimize
      features_to_optimize = all_features.dup
      missing_features = features_to_optimize - df.names
      if missing_features.any?
        logger.warn("The following features are not in the dataframe: #{missing_features}")
      end
      available_features = features_to_optimize - missing_features
      logger.info("Features available for optimization: #{available_features.size} out of #{features_to_optimize.size}")
      available_features
    end

    def strategy
      Ltr::Optimize::FeatureSelection::Strategy.build(
        strategy_name,
        trial: trial,
        min_features: min_features,
        complexity_penalty: complexity_penalty
      )
    end

    def trial
      Ltr::Optimize::FeatureSelection::Trial.new(
        dataset,
        config,
        hyperparameters: hyperparameters,
        metric_to_optimize: metric_to_optimize,
        evaluation_cache: evaluation_cache,
        nthread: nthread
      )
    end

    def evaluation_cache
      @evaluation_cache ||= Ltr::Train::EvaluationCache.for_metric(
        df,
        split: optimization_split,
        config: config,
        metric: metric_to_optimize,
        split_cache: split_cache
      )
    end

    def separate_optimized_features(optimized_features)
      optimized_search_time_features = optimized_features & search_time_features
      optimized_derived_features = optimized_features & derived_feature_names
      optimized_feature_store_features = optimized_features & feature_store_features

      logger.info("Optimized search time features: #{optimized_search_time_features}")
      logger.info("Optimized derived features: #{optimized_derived_features}")
      logger.info("Optimized feature store features: #{optimized_feature_store_features}")

      {
        search_time_features: optimized_search_time_features + optimized_derived_features,
        feature_store_features: optimized_feature_store_features,
      }
    end

    def logger
      Ltr.config.logger
    end
end
