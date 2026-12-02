# frozen_string_literal: true

# Builds the feature store in memory for the local model file and the SageMaker model archive.

class Ltr::Deploy::FeatureStoreDeployer
  extend Ltr::Callable

  def self.for_deployment(config, dataset:)
    return unless config.feature_store&.dig("include_in_deployment") == true

    Ltr.config.logger.info("[FeatureStoreDeployer] Building feature store data for deployment")
    call(config, dataset: dataset)
  end

  def initialize(config, dataset:)
    @config = config
    @dataset = dataset
    @feature_store_config = config.feature_store
  end

  # Builds a hash of feature name to doc id to value.
  # The features come from SSM when `ssm.enabled` is true, else from `feature_store.features`.
  # A doc with no value in the dataset gets its value from the fallback totals in the serving file, when it has one.
  # Returns `nil` when that list is empty, because there is nothing to store.
  # On an error it reports the error and raises it again.
  def call
    validate_input!
    generate_feature_store_data
  rescue => error
    logger.error("FeatureStoreDeployer failed: #{error.message}")
    logger.error(error.backtrace.join("\n")) if error.backtrace
    Ltr.config.report_error(error, message: "Error while deploying feature store data")
    raise
  end

  private

    attr_reader :config, :feature_store_config, :dataset

    def validate_input!
      raise "Missing feature_store config fields: features" if Ltr::Ssm::ParameterPaths.missing_value?(:feature_store_features, feature_store_config["features"])
    end

    def generate_feature_store_data
      inference_features = load_inference_features

      if inference_features.empty?
        logger.info("[FeatureStoreDeployer] No feature store features were selected, so the model is deployed without a feature store")
        return
      end

      product_features = Ltr::Deploy::FeatureExtractor.call(config, inference_features)
      feature_store_data = inference_features.index_with { {} }

      product_features.each do |product_id, features|
        features.each do |feature_name, value|
          feature_store_data[feature_name][product_id] = value
        end
      end

      fill_from_fallback_totals(feature_store_data)
    end

    def fill_from_fallback_totals(feature_store_data)
      dataset.fetch(Ltr::Features::TransformStore::FALLBACK_FEATURE_TOTALS_KEY.to_s, {}).each do |doc_id, totals|
        totals.slice(*feature_store_data.keys).each do |feature_name, value|
          feature_store_data[feature_name][doc_id] = value unless feature_store_data[feature_name].key?(doc_id)
        end
      end

      feature_store_data
    end

    def load_inference_features
      return feature_store_config["features"] unless config.ssm_enabled?

      logger.info("[FeatureStoreDeployer] Loading optimized features from SSM")
      ssm_feature_source.load(:feature_store_features)
    end

    def ssm_feature_source
      @ssm_feature_source ||= Ltr::Deploy::SsmFeatureSource.new(config, log_prefix: "FeatureStoreDeployer")
    end

    def logger
      Ltr.config.logger
    end
end
