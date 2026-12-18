# frozen_string_literal: true

# Loads the feature lists and hyperparameters from SSM parameters.

class Ltr::Ssm::Loader
  extend Ltr::Callable

  HTTP_READ_TIMEOUT_SECONDS = 0.5

  # Limits SSM overrides to searched keys so edits to other config values take effect without updating SSM.
  def self.merge_hyperparameters(config, stored_hyperparameters)
    search_space = config.optimization["hyperparameter_search_space"] || {}
    searched_keys = search_space.keys.map(&:to_s)
    config_values = config.hyperparameters.transform_keys(&:to_s)
    stored_values = stored_hyperparameters.transform_keys(&:to_s)
    applied = stored_values.slice(*searched_keys)
    ignored_keys = (stored_values.keys - searched_keys).select { |key| stored_values[key] != config_values[key] }
    if ignored_keys.any?
      ignored = ignored_keys.map do |key|
        config_value = config_values.key?(key) ? config_values[key].inspect : "(not set)"
        "#{key}: ssm=#{stored_values[key].inspect} config=#{config_value}"
      end
      Ltr.config.logger.warn("Ignored SSM hyperparameters outside the search space: #{ignored.join(", ")}")
    end
    Ltr.config.logger.info("Applied #{applied.size} SSM hyperparameters")
    config_values.merge(applied)
  end

  def initialize(config, load_all_features: false, load_feature_store_features: false, load_hyperparameters: false)
    @ssm_config = config.ssm
    @requested = { all_features: load_all_features, feature_store_features: load_feature_store_features, hyperparameters: load_hyperparameters }
  end

  # Returns a hash with only the values that were asked for: `:all_features`, `:feature_store_features` and `:hyperparameters`.
  # The values are parsed JSON, so hyperparameter keys are strings.
  # Raises `ArgumentError` when the path for a requested value is not configured.
  # It does not check `ssm.enabled`. AWS errors such as `Aws::SSM::Errors::ParameterNotFound` pass through.
  def call
    validate_config!
    create_ssm_client

    requested_parameters.to_h { |parameter| [parameter, load_parameter_from_ssm(parameter)] }
  end

  private

    attr_reader :ssm_config, :ssm_client, :requested

    def requested_parameters
      Ltr::Ssm::ParameterPaths::KEYS.keys.select { |parameter| requested[parameter] }
    end

    def param_path(parameter)
      ssm_config&.dig(Ltr::Ssm::ParameterPaths::KEYS.fetch(parameter))
    end

    def validate_config!
      requested_parameters.each do |parameter|
        raise ArgumentError, "SSM #{parameter} path not configured" if param_path(parameter).blank?
      end
    end

    def create_ssm_client
      Ltr::OptionalDependency.require!("aws-sdk-ssm", feature: "SSM parameters")
      @ssm_client = Aws::SSM::Client.new(http_read_timeout: HTTP_READ_TIMEOUT_SECONDS)
    end

    def load_parameter_from_ssm(parameter)
      parameter_path = param_path(parameter)
      logger.info("Loading optimized #{parameter} from SSM: #{parameter_path}")
      response = ssm_client.get_parameter(name: parameter_path)
      value = JSON.parse(response.parameter.value)
      logger.info("Successfully loaded #{parameter} from SSM")
      value
    end

    def logger
      Ltr.config.logger
    end
end
