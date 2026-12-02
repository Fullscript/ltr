# frozen_string_literal: true

# Saves the feature lists and hyperparameters to SSM parameters.

class Ltr::Ssm::Saver
  extend Ltr::Callable

  MAX_VALUE_BYTES = 8192

  def initialize(config)
    @config = config
  end

  # Writes `all_features`, `feature_store_features` and `hyperparameters` to their SSM parameters as JSON, replacing old values.
  # It uses the Intelligent-Tiering tier, so a value over 4 KB is stored as an Advanced parameter.
  # Raises `ArgumentError` when a value is missing (see `ParameterPaths.missing_value?`), when a path is blank, or when a JSON value is over `MAX_VALUE_BYTES`.
  # The size check runs before the first write, so an oversize value stores none of the three parameters.
  def call
    validate_config!
    validate_value_sizes!
    create_ssm_client
    values.each { |parameter, value| save_parameter(parameter, value) }
  end

  private

    attr_reader :config, :ssm_client

    def values
      {
        all_features: config.all_features,
        feature_store_features: config.feature_store_features,
        hyperparameters: config.hyperparameters,
      }
    end

    def param_path(parameter)
      config.ssm.dig(Ltr::Ssm::ParameterPaths::KEYS.fetch(parameter))
    end

    def validate_config!
      values.each do |parameter, value|
        raise ArgumentError, "#{parameter} cannot be empty" if Ltr::Ssm::ParameterPaths.missing_value?(parameter, value)
      end
      Ltr::Ssm::ParameterPaths::KEYS.each_key do |parameter|
        raise ArgumentError, "SSM #{parameter} path not configured" if param_path(parameter).blank?
      end
    end

    def validate_value_sizes!
      values.each do |parameter, value|
        bytesize = value.to_json.bytesize
        next if bytesize <= MAX_VALUE_BYTES

        raise ArgumentError, "SSM #{parameter} is #{bytesize} bytes. The limit is #{MAX_VALUE_BYTES}"
      end
    end

    def create_ssm_client
      Ltr::OptionalDependency.require!("aws-sdk-ssm", feature: "SSM parameters")
      @ssm_client = Aws::SSM::Client.new(http_read_timeout: Ltr::Ssm::Loader::HTTP_READ_TIMEOUT_SECONDS)
    end

    def save_parameter(parameter, value)
      ssm_client.put_parameter(
        name: param_path(parameter),
        value: value.to_json,
        type: "String",
        tier: "Intelligent-Tiering",
        overwrite: true,
        description: "Optimized #{parameter} for LTR model"
      )

      Ltr.config.logger.info("Successfully saved optimized #{parameter} to SSM: #{param_path(parameter)}")
    end
end
