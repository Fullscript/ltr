# frozen_string_literal: true

# Loads feature lists from SSM.

class Ltr::Deploy::SsmFeatureSource
  LOAD_OPTIONS = {
    all_features: :load_all_features,
    feature_store_features: :load_feature_store_features,
  }.freeze

  def initialize(config, log_prefix:)
    @config = config
    @log_prefix = log_prefix
  end

  # Loads the feature list for `key` from SSM. The key is `:all_features` or `:feature_store_features`.
  # Raises `KeyError` for any other key, and `RuntimeError` when the list is missing (see `Ltr::Ssm::ParameterPaths.missing_value?`).
  def load(key)
    ssm_data = Ltr::Ssm::Loader.call(config, LOAD_OPTIONS.fetch(key) => true)
    features = ssm_data[key]

    raise "No #{key} found in SSM data" if Ltr::Ssm::ParameterPaths.missing_value?(key, features)

    logger.info("[#{log_prefix}] Successfully loaded #{features.length} #{key} from SSM")
    features
  end

  private

    attr_reader :config, :log_prefix

    def logger
      Ltr.config.logger
    end
end
