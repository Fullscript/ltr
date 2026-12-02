# frozen_string_literal: true

# Deploys the trained model to a SageMaker endpoint.

class Ltr::Deploy::SagemakerDeployer
  extend Ltr::Callable

  def initialize(config:, booster:)
    @config = config
    @booster = booster
    @region = config.s3_region
    @bucket = config.deploy["sagemaker_bucket"]
    @role_arn = config.deploy["execution_role"]

    @model_name = config.model_name
    @stamped_model_name = "#{@model_name}-#{Time.now.to_i}"
    @endpoint_config_name = "#{@stamped_model_name}-config"
    @endpoint_name = "#{@model_name}-endpoint"
  end

  # Packages the model, uploads it and creates or updates the SageMaker endpoint.
  # Feature store data goes into the package only when `feature_store.include_in_deployment` is `true`.
  # The model file holds the feature transform steps and the one-hot column names from training.
  # The feature list comes from SSM when `ssm.enabled` is true, else from the config.
  # Waits until the endpoint is `InService`, then returns the endpoint info hash.
  # Raises when the endpoint fails, rolls back to the old config, or does not become ready in time.
  def call
    dataset = Ltr::Features::TransformStore.read_dataset(config)
    Ltr::Features::TransformStore.write_model_attributes(booster, config, dataset)
    packager = build_packager(Ltr::Deploy::FeatureStoreDeployer.for_deployment(config, dataset: dataset))
    endpoint = build_endpoint(packager)
    tarball_path = packager.package_model_and_code
    packager.upload_model_tarball(tarball_path)
    endpoint.create_model
    endpoint.create_endpoint_config
    endpoint.create_or_update_endpoint
    endpoint.wait_for_endpoint
    endpoint.get_endpoint_info
  end

  private

    attr_reader :config, :booster, :stamped_model_name,
      :region, :bucket, :role_arn,
      :model_name, :endpoint_config_name, :endpoint_name

    def build_packager(feature_store_data)
      Ltr::Deploy::ModelPackager.new(
        booster: booster,
        bucket: bucket,
        stamped_model_name: stamped_model_name,
        features: -> { inference_features },
        feature_store_data: feature_store_data
      )
    end

    def build_endpoint(packager)
      Ltr::Deploy::SagemakerEndpoint.new(
        region: region,
        role_arn: role_arn,
        deploy_config: config.deploy,
        stamped_model_name: stamped_model_name,
        endpoint_config_name: endpoint_config_name,
        endpoint_name: endpoint_name,
        model_s3_uri: packager.model_s3_uri
      )
    end

    def inference_features
      @inference_features ||= if config.ssm_enabled?
        logger.info("[SagemakerDeployer] Loading optimized features from SSM")
        ssm_feature_source.load(:all_features)
      else
        config.all_features
      end
    end

    def ssm_feature_source
      @ssm_feature_source ||= Ltr::Deploy::SsmFeatureSource.new(config, log_prefix: "SagemakerDeployer")
    end

    def logger
      Ltr.config.logger
    end
end
