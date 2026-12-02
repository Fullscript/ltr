# frozen_string_literal: true

# Sends an inference request to the local or SageMaker backend.

class Ltr::Inference::Base
  extend Ltr::Callable

  LOCAL_BACKEND = "local"
  SAGEMAKER_BACKEND = "sagemaker"

  # `options` may hold `:custom_model_path` for the local backend or `:custom_model_endpoint` for SageMaker.
  def initialize(payload, config, backend_type = nil, **options)
    @payload = payload
    @config = config
    @backend_type = backend_type
    @options = options
  end

  # Sends the payload to the chosen backend and returns its response.
  # Without a backend type it uses local when `deploy.local` is `true` and SageMaker if not.
  # Raises `ArgumentError` for any other backend type.
  def call
    case backend_type
    when LOCAL_BACKEND
      call_local_backend
    when SAGEMAKER_BACKEND
      call_sagemaker_backend
    else
      raise ArgumentError, "Unknown backend type: #{backend_type}. Must be '#{LOCAL_BACKEND}' or '#{SAGEMAKER_BACKEND}'"
    end
  end

  private

    attr_reader :payload, :config, :options

    def backend_type
      return @backend_type if @backend_type

      config.local_deploy_enabled? ? LOCAL_BACKEND : SAGEMAKER_BACKEND
    end

    def call_local_backend
      custom_model_path = options[:custom_model_path]
      Ltr::Inference::LocalReranker.call(payload, config, custom_model_path)
    end

    def call_sagemaker_backend
      custom_model_endpoint = options[:custom_model_endpoint]
      Ltr::Inference::SagemakerClient.call(payload, config, custom_model_endpoint)
    end
end
