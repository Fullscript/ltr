# frozen_string_literal: true

# Calls a SageMaker endpoint to score a payload.

class Ltr::Inference::SagemakerClient
  extend Ltr::Callable

  DEFAULT_OPEN_TIMEOUT = 0.5
  DEFAULT_READ_TIMEOUT = 0.5

  # Raises `ArgumentError` when `config` is nil and no endpoint is given.
  def initialize(payload, config, custom_model_endpoint = nil)
    @payload = payload
    @config = config
    @_model_endpoint = custom_model_endpoint.presence
    raise ArgumentError, "custom_model_endpoint is required when config is nil" if config.nil? && @_model_endpoint.nil?
  end

  # Sends the payload to the endpoint and returns the parsed JSON response.
  # The endpoint is the custom one, else `<model name>-endpoint`.
  # The open and read timeouts are 0.5 seconds unless `inference.sagemaker` sets them.
  def call
    response = sagemaker_client.invoke_endpoint(
      endpoint_name: model_endpoint,
      content_type: "application/json",
      body: payload.to_json
    )
    JSON.parse(response.body.read)
  end

  private

    attr_reader :payload, :config

    def sagemaker_client
      @_sagemaker_client ||= begin
        Ltr::OptionalDependency.require!("aws-sdk-sagemakerruntime", feature: "SageMaker inference")
        Aws::SageMakerRuntime::Client.new(
          http_open_timeout: open_timeout,
          http_read_timeout: read_timeout
        )
      end
    end

    def open_timeout
      sagemaker_settings.fetch("open_timeout", DEFAULT_OPEN_TIMEOUT)
    end

    def read_timeout
      sagemaker_settings.fetch("read_timeout", DEFAULT_READ_TIMEOUT)
    end

    def sagemaker_settings
      return {} if config.nil?

      config.inference.fetch("sagemaker", {})
    end

    def model_endpoint
      @_model_endpoint ||= "#{config.model_name}-endpoint"
    end
end
