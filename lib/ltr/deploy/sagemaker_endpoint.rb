# frozen_string_literal: true

# Creates the SageMaker model, endpoint config and endpoint and waits until the endpoint is ready.

class Ltr::Deploy::SagemakerEndpoint
  # The SageMaker XGBoost container serves the model. It loads `inference.py` as a user module and calls its `transform_fn`.
  IMAGE = "sagemaker-xgboost:3.0-5"

  # Registry account of the 3.0-5 image in each region. AWS publishes no 3.0-5 image in ap-east-2, ap-southeast-5,
  # ap-southeast-6, ap-southeast-7 and mx-central-1. A deploy there must set `deploy.image_uri`.
  IMAGE_REGISTRY_ACCOUNTS = {
    "af-south-1" => "510948584623",
    "ap-east-1" => "651117190479",
    "ap-northeast-1" => "354813040037",
    "ap-northeast-2" => "366743142698",
    "ap-northeast-3" => "867004704886",
    "ap-south-1" => "720646828776",
    "ap-south-2" => "628508329040",
    "ap-southeast-1" => "121021644041",
    "ap-southeast-2" => "783357654285",
    "ap-southeast-3" => "951798379941",
    "ap-southeast-4" => "106583098589",
    "ca-central-1" => "341280168497",
    "ca-west-1" => "190319476487",
    "eu-central-1" => "492215442770",
    "eu-central-2" => "680994064768",
    "eu-north-1" => "662702820516",
    "eu-south-1" => "978288397137",
    "eu-south-2" => "104374241257",
    "eu-west-1" => "141502667606",
    "eu-west-2" => "764974769150",
    "eu-west-3" => "659782779980",
    "il-central-1" => "898809789911",
    "me-central-1" => "272398656194",
    "me-south-1" => "801668240914",
    "sa-east-1" => "737474898029",
    "us-east-1" => "683313688378",
    "us-east-2" => "257758044811",
    "us-west-1" => "746614075791",
    "us-west-2" => "246618743249",
  }.freeze

  ENDPOINT_CONFIG_SETTLE_SECONDS = 2

  # Uses `deploy.image_uri` when it is set. Otherwise it uses `IMAGE` in the region's registry account.
  # Raises when neither exists, or when the image is not an ECR image in the region,
  # so a deploy fails before it uploads anything.
  def initialize(region:, role_arn:, deploy_config:, stamped_model_name:, endpoint_config_name:, endpoint_name:,
    model_s3_uri:)
    @region = region
    @role_arn = role_arn
    @deploy_config = deploy_config
    @stamped_model_name = stamped_model_name
    @endpoint_config_name = endpoint_config_name
    @endpoint_name = endpoint_name
    @model_s3_uri = model_s3_uri
    @image_uri = deploy_config["image_uri"].presence || built_in_image_uri
    raise_unless_ecr_image_in_region
    Ltr::OptionalDependency.require!("aws-sdk-sagemaker", feature: "SageMaker deployment")
  end

  # Creates the SageMaker model from the uploaded model tarball.
  def create_model
    sagemaker_client.create_model(
      model_name: stamped_model_name,
      primary_container: {
        image: image_uri,
        model_data_url: model_s3_uri,
        environment: {
          "SAGEMAKER_PROGRAM" => "inference.py",
          "SAGEMAKER_SUBMIT_DIRECTORY" => "/opt/ml/model/code",
          "PYTHONPATH" => "/opt/ml/model/code",
        },
        image_config: { repository_access_mode: "Platform" },
      },
      execution_role_arn: role_arn
    )
  end

  # Creates the endpoint config with one variant.
  # The instance type and count come from the deploy config. They default to `ml.m5.large` and 1.
  # Then it sleeps `ENDPOINT_CONFIG_SETTLE_SECONDS`.
  def create_endpoint_config
    sagemaker_client.create_endpoint_config(
      endpoint_config_name: endpoint_config_name,
      production_variants: [
        {
          variant_name: "primary",
          model_name: stamped_model_name,
          initial_instance_count: deploy_config["instance_count"] || 1,
          instance_type: deploy_config["instance_type"] || "ml.m5.large",
          initial_variant_weight: 1.0,
        },
      ]
    )
    sleep ENDPOINT_CONFIG_SETTLE_SECONDS
  end

  # Creates the endpoint. When SageMaker says it already exists, updates it with the new endpoint config.
  # Any other SageMaker error is raised.
  def create_or_update_endpoint
    sagemaker_client.create_endpoint(
      endpoint_name: endpoint_name,
      endpoint_config_name: endpoint_config_name
    )
  rescue Aws::SageMaker::Errors::ServiceError => e
    # SageMaker has no upsert, so an existing endpoint is detected from the error text and updated.
    msg = e.message.to_s
    if msg.include?("Cannot create already existing endpoint") && msg.include?(endpoint_name)
      sagemaker_client.update_endpoint(
        endpoint_name: endpoint_name,
        endpoint_config_name: endpoint_config_name
      )
    else
      raise
    end
  end

  # Polls until the endpoint is `InService` on the new endpoint config. By default it checks 60 times, 60 seconds apart.
  # When `InService` shows a different config name, the update rolled back and it raises `Ltr::DeployError`.
  # It keeps polling on `Creating`, `Updating`, `SystemUpdating` and `RollingBack`. It raises on `Failed` and on any other status.
  # It also raises when the attempts run out. It does not sleep after the last attempt.
  def wait_for_endpoint(attempts: 60, interval: 60)
    1.upto(attempts) do |attempt|
      status, reason, serving_config_name = fetch_endpoint_status

      case status
      when "InService"
        raise_if_rolled_back(serving_config_name, reason)
        return true
      when "Failed"
        raise Ltr::DeployError, "Endpoint failed: #{reason}"
      when "Creating", "Updating", "SystemUpdating", "RollingBack"
        next if attempt == attempts

        logger.info("[SagemakerDeployer] Endpoint '#{endpoint_name}' not ready yet, retrying in #{interval} seconds...")
        sleep interval
      else
        raise Ltr::DeployError, "Unexpected status: #{status}"
      end
    end

    raise Ltr::DeployError, "Timeout waiting for endpoint '#{endpoint_name}' to be ready"
  end

  # Returns a hash with the endpoint name, ARN, status and creation and last modified times.
  def get_endpoint_info
    response = sagemaker_client.describe_endpoint(endpoint_name: endpoint_name)

    {
      endpoint_name: endpoint_name,
      endpoint_arn: response.endpoint_arn,
      status: response.endpoint_status,
      creation_time: response.creation_time,
      last_modified_time: response.last_modified_time,
    }
  end

  private

    attr_reader :region, :role_arn, :deploy_config, :stamped_model_name, :endpoint_config_name, :endpoint_name,
      :model_s3_uri, :image_uri

    def built_in_image_uri
      account = IMAGE_REGISTRY_ACCOUNTS.fetch(region) do
        raise "Unsupported region: #{region}. Set deploy.image_uri to a sagemaker-xgboost image in that region."
      end
      "#{account}.dkr.ecr.#{region}.amazonaws.com/#{IMAGE}"
    end

    def raise_unless_ecr_image_in_region
      ecr_host = "dkr.ecr.#{region}.amazonaws.com"
      return if image_uri.match?(%r{\A\d{12}\.#{Regexp.escape(ecr_host)}/})

      raise "deploy.image_uri must be an ECR image in #{region}, on the host <12-digit account>.#{ecr_host} " \
        "(got #{image_uri})"
    end

    def fetch_endpoint_status
      response = sagemaker_client.describe_endpoint(endpoint_name: endpoint_name)
      [response.endpoint_status, response.failure_reason, response.endpoint_config_name]
    end

    def raise_if_rolled_back(serving_config_name, reason)
      return if serving_config_name == endpoint_config_name

      message = "Endpoint '#{endpoint_name}' is serving '#{serving_config_name}' instead of '#{endpoint_config_name}'."
      message += " Reason: #{reason}" unless reason.to_s.empty?
      raise Ltr::DeployError, message
    end

    def sagemaker_client
      @sagemaker_client ||= Aws::SageMaker::Client.new(region: region)
    end

    def logger
      Ltr.config.logger
    end
end
