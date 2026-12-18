# frozen_string_literal: true

# Runs feature and hyperparameter optimization, then writes the results to the config and SSM.

class Ltr::Optimize::OptimizePipeline
  extend Ltr::Callable

  def initialize(config)
    @config = config
  end

  # Selects features, then tunes hyperparameters on the selected features.
  # When SSM is enabled, its hyperparameters override config values only for searched keys.
  # Then it rewrites the config file, and saves to SSM when SSM is enabled.
  # Returns a `Ltr::PipelineResult` with `features`, `hyperparameters` and `ssm_saved`.
  def call
    logger.info("Starting optimization pipeline")

    dataframe = load_dataset
    load_hyperparameters_from_ssm
    dataset = Ltr::Optimize::OptimizationDataset.new(dataframe, config)

    logger.info("Starting feature optimization...")
    features_optimized = Ltr::Optimize::OptimizeFeatures.call(dataset, config)

    all_features = optimized_all_features(features_optimized)
    hyperparameters_optimized = optimize_hyperparameters(dataset, all_features)

    logger.info("Updating configuration with optimized parameters...")
    update_config(features_optimized, hyperparameters_optimized, all_features)
    logger.info("Configuration update completed")

    logger.info("Saving optimized parameters to SSM...")
    ssm_saved = save_to_ssm
    logger.info("Optimization pipeline completed successfully")

    Ltr::PipelineResult.new(
      features: features_optimized,
      hyperparameters: hyperparameters_optimized,
      ssm_saved: ssm_saved
    )
  end

  # Writes the optimized features and hyperparameters to the config object and the config file.
  # The derived features in `features_optimized[:search_time_features]` are written as search time features.
  # `all_features` is written as `optimized_features`, so training uses exactly that list.
  def update_config(features_optimized, hyperparameters_optimized, all_features)
    config.search_time_features = features_optimized[:search_time_features]
    config.feature_store_features = features_optimized[:feature_store_features]
    config.optimized_features = all_features
    config.hyperparameters = hyperparameters_optimized
    config.save!
  end

  # Saves the optimized values to SSM when `ssm.enabled` is `true`. Returns true if it saved and false if not.
  # Call this after `update_config` so SSM receives the newly optimized values.
  def save_to_ssm
    if config.ssm_enabled?
      logger.info("SSM is enabled, saving optimized parameters...")
      Ltr::Ssm::Saver.call(config)
      logger.info("Parameters saved to SSM successfully")
      true
    else
      logger.info("SSM is disabled, skipping SSM save")
      false
    end
  end

  private

    attr_reader :config

    def load_dataset
      logger.info("Loading dataset for optimization...")
      df = Ltr::Data::DatasetLoader.load(config)
      logger.info("Dataset loaded. Rows: #{df.length}, Columns: #{df.keys.length}")
      df
    end

    def load_hyperparameters_from_ssm
      return unless config.ssm_enabled?

      Ltr::OptionalDependency.require!("aws-sdk-ssm", feature: "SSM parameters")
      begin
        result = Ltr::Ssm::Loader.call(config, load_hyperparameters: true)
        config.hyperparameters = result[:hyperparameters]&.then do |params|
          Ltr::Ssm::Loader.merge_hyperparameters(config, params)
        end
        logger.info("Loaded SSM hyperparameters for optimization")
      rescue Aws::SSM::Errors::ParameterNotFound
        logger.info("No SSM hyperparameters found, using config values")
      end
    end

    def optimized_all_features(features_optimized)
      (features_optimized[:search_time_features] + features_optimized[:feature_store_features]).uniq
    end

    def optimize_hyperparameters(dataset, all_features)
      logger.info("Starting hyperparameter optimization...")
      Ltr::Optimize::OptimizeHyperparameters.call(dataset, config, features: all_features)
    end

    def logger
      Ltr.config.logger
    end
end
