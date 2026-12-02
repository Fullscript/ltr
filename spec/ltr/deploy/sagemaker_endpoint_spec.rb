# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Deploy::SagemakerEndpoint, :aws_sagemaker do
  let(:region) { "us-east-1" }
  let(:deploy_config) { { "instance_type" => "ml.m5.large", "instance_count" => 1 } }
  let(:endpoint) do
    described_class.new(
      region: region,
      role_arn: "arn",
      deploy_config: deploy_config,
      stamped_model_name: "my-model-123",
      endpoint_config_name: "my-model-123-config",
      endpoint_name: "my-model-endpoint",
      model_s3_uri: "s3://some-bucket/model.tar.gz"
    )
  end
  let(:sagemaker_client) { instance_double(Aws::SageMaker::Client) }
  let(:service_error) { Aws::SageMaker::Errors::ServiceError }

  before do
    allow(Aws::SageMaker::Client).to receive(:new).and_return(sagemaker_client)
    allow(endpoint).to receive(:sleep)
  end

  def build_endpoint(region:, deploy_config:)
    described_class.new(
      region: region, role_arn: "arn", deploy_config: deploy_config, stamped_model_name: "m", endpoint_config_name: "c",
      endpoint_name: "e", model_s3_uri: "s3://b/k"
    )
  end

  describe "choosing the inference image" do
    let(:unlisted_region) { "eu-west-9" }
    let(:unlisted_region_image_uri) { "123456789012.dkr.ecr.eu-west-9.amazonaws.com/sagemaker-xgboost:3.0-5" }

    before { allow(sagemaker_client).to receive(:create_model) }

    def expect_image(image)
      expect(sagemaker_client).to have_received(:create_model).with(
        hash_including(primary_container: hash_including(image: image))
      )
    end

    it "uses the AWS image for the region when the deploy config has no image_uri" do
      build_endpoint(region: "us-west-2", deploy_config: {}).create_model

      expect_image("246618743249.dkr.ecr.us-west-2.amazonaws.com/sagemaker-xgboost:3.0-5")
    end

    it "uses the us-east-1 account of the XGBoost image by default" do
      build_endpoint(region: "us-east-1", deploy_config: {}).create_model

      expect_image("683313688378.dkr.ecr.us-east-1.amazonaws.com/sagemaker-xgboost:3.0-5")
    end

    it "uses that region's own account when it differs from the us-east-1 one" do
      build_endpoint(region: "eu-west-1", deploy_config: {}).create_model

      expect_image("141502667606.dkr.ecr.eu-west-1.amazonaws.com/sagemaker-xgboost:3.0-5")
    end

    # AWS publishes no 3.0-5 XGBoost image in these regions.
    %w[ap-east-2 ap-southeast-5 ap-southeast-6 ap-southeast-7 mx-central-1].each do |dropped_region|
      it "raises in #{dropped_region} when the deploy config has no image_uri" do
        expect { build_endpoint(region: dropped_region, deploy_config: {}) }
          .to raise_error("Unsupported region: #{dropped_region}. Set deploy.image_uri to a sagemaker-xgboost image in that region.")
      end

      it "uses image_uri in #{dropped_region}" do
        own_image_uri = "123456789012.dkr.ecr.#{dropped_region}.amazonaws.com/sagemaker-xgboost:3.0-5"

        build_endpoint(region: dropped_region, deploy_config: { "image_uri" => own_image_uri }).create_model

        expect_image(own_image_uri)
      end
    end

    it "tells the container which program to run and where its code is" do
      build_endpoint(region: "us-east-1", deploy_config: {}).create_model

      expect(sagemaker_client).to have_received(:create_model).with(
        hash_including(
          primary_container: hash_including(
            environment: {
              "SAGEMAKER_PROGRAM" => "inference.py",
              "SAGEMAKER_SUBMIT_DIRECTORY" => "/opt/ml/model/code",
              "PYTHONPATH" => "/opt/ml/model/code",
            }
          )
        )
      )
    end

    it "builds an endpoint from the built-in image in every listed region" do
      described_class::IMAGE_REGISTRY_ACCOUNTS.each_key do |listed_region|
        expect { build_endpoint(region: listed_region, deploy_config: {}) }.not_to raise_error
      end
    end

    it "deploys in a region with no built-in image when the deploy config sets image_uri" do
      build_endpoint(region: unlisted_region, deploy_config: { "image_uri" => unlisted_region_image_uri }).create_model

      expect_image(unlisted_region_image_uri)
    end

    it "prefers image_uri over the built-in image for a US region" do
      own_image_uri = "123456789012.dkr.ecr.us-east-1.amazonaws.com/my-inference:1"
      build_endpoint(region: "us-east-1", deploy_config: { "image_uri" => own_image_uri }).create_model

      expect_image(own_image_uri)
    end

    it "raises before any upload when image_uri is an ECR image in another region" do
      us_image_uri = "683313688378.dkr.ecr.us-east-1.amazonaws.com/sagemaker-xgboost:3.0-5"

      expect { build_endpoint(region: "eu-west-1", deploy_config: { "image_uri" => us_image_uri }) }
        .to raise_error(
          "deploy.image_uri must be an ECR image in eu-west-1, on the host " \
          "<12-digit account>.dkr.ecr.eu-west-1.amazonaws.com (got #{us_image_uri})"
        )
    end

    it "raises when image_uri is not an ECR image" do
      expect { build_endpoint(region: "eu-west-1", deploy_config: { "image_uri" => "docker.io/library/sagemaker-xgboost:3.0-5" }) }
        .to raise_error(/deploy\.image_uri must be an ECR image in eu-west-1/)
    end

    it "raises when the region has no built-in image and the deploy config has no image_uri" do
      expect { build_endpoint(region: unlisted_region, deploy_config: {}) }
        .to raise_error("Unsupported region: eu-west-9. Set deploy.image_uri to a sagemaker-xgboost image in that region.")
    end

    it "uses the AWS image for the region when image_uri is an empty string" do
      build_endpoint(region: "us-west-2", deploy_config: { "image_uri" => "" }).create_model

      expect_image("246618743249.dkr.ecr.us-west-2.amazonaws.com/sagemaker-xgboost:3.0-5")
    end
  end

  it "defaults to one ml.m5.large instance when the deploy config names neither" do
    defaults = described_class.new(
      region: region, role_arn: "arn", deploy_config: {}, stamped_model_name: "m", endpoint_config_name: "c",
      endpoint_name: "e", model_s3_uri: "s3://b/k"
    )
    allow(defaults).to receive(:sleep)
    allow(sagemaker_client).to receive(:create_endpoint_config)

    defaults.create_endpoint_config

    expect(sagemaker_client).to have_received(:create_endpoint_config).with(
      hash_including(production_variants: [hash_including(initial_instance_count: 1, instance_type: "ml.m5.large")])
    )
  end

  it "updates the endpoint when create reports it already exists" do
    allow(sagemaker_client).to receive(:create_endpoint)
      .and_raise(service_error.new(nil, "Cannot create already existing endpoint my-model-endpoint"))
    allow(sagemaker_client).to receive(:update_endpoint)

    endpoint.create_or_update_endpoint

    expect(sagemaker_client).to have_received(:update_endpoint)
      .with(endpoint_name: "my-model-endpoint", endpoint_config_name: a_string_ending_with("-config"))
  end

  it "re-raises any other create_endpoint error without updating" do
    allow(sagemaker_client).to receive(:create_endpoint).and_raise(service_error.new(nil, "quota exceeded"))
    allow(sagemaker_client).to receive(:update_endpoint)

    expect { endpoint.create_or_update_endpoint }.to raise_error(service_error, "quota exceeded")
    expect(sagemaker_client).not_to have_received(:update_endpoint)
  end

  it "re-raises when the already-exists error names a different endpoint" do
    allow(sagemaker_client).to receive(:create_endpoint)
      .and_raise(service_error.new(nil, "Cannot create already existing endpoint other-endpoint"))
    allow(sagemaker_client).to receive(:update_endpoint)

    expect { endpoint.create_or_update_endpoint }.to raise_error(service_error, /other-endpoint/)
    expect(sagemaker_client).not_to have_received(:update_endpoint)
  end

  describe "waiting for the endpoint" do
    def status(value, reason = nil, config_name = "my-model-123-config")
      instance_double(
        Aws::SageMaker::Types::DescribeEndpointOutput,
        endpoint_status: value, failure_reason: reason, endpoint_config_name: config_name
      )
    end

    it "keeps polling while the endpoint is Creating or Updating, then returns on InService" do
      allow(sagemaker_client).to receive(:describe_endpoint).and_return(status("Creating"), status("Updating"), status("InService"))

      endpoint.wait_for_endpoint

      expect(sagemaker_client).to have_received(:describe_endpoint).exactly(3).times
      expect(endpoint).to have_received(:sleep).with(60).twice
    end

    it "keeps polling while SageMaker reports SystemUpdating" do
      allow(sagemaker_client).to receive(:describe_endpoint).and_return(status("SystemUpdating"), status("InService"))

      endpoint.wait_for_endpoint

      expect(sagemaker_client).to have_received(:describe_endpoint).twice
      expect(endpoint).to have_received(:sleep).with(60).once
    end

    it "keeps polling while SageMaker reports RollingBack" do
      allow(sagemaker_client).to receive(:describe_endpoint).and_return(status("RollingBack"), status("InService"))

      endpoint.wait_for_endpoint

      expect(sagemaker_client).to have_received(:describe_endpoint).twice
      expect(endpoint).to have_received(:sleep).with(60).once
    end

    it "raises when the endpoint is InService on the old config after a rolled-back update" do
      allow(sagemaker_client).to receive(:describe_endpoint)
        .and_return(status("Updating", nil, "old-config"), status("InService", "health check failed", "old-config"))

      expect { endpoint.wait_for_endpoint }.to raise_error(
        Ltr::DeployError,
        "Endpoint 'my-model-endpoint' is serving 'old-config' instead of 'my-model-123-config'. Reason: health check failed"
      )
    end

    it "raises when the endpoint is InService on the old config and gives no failure reason" do
      allow(sagemaker_client).to receive(:describe_endpoint).and_return(status("InService", nil, "old-config"))

      expect { endpoint.wait_for_endpoint }.to raise_error(Ltr::DeployError, /serving 'old-config' instead of 'my-model-123-config'/)
    end

    it "returns true when the endpoint is InService on the new config even with a leftover failure reason" do
      allow(sagemaker_client).to receive(:describe_endpoint).and_return(status("InService", "old health check failure"))

      expect(endpoint.wait_for_endpoint).to be(true)
    end

    it "raises with the failure reason when the endpoint Failed" do
      allow(sagemaker_client).to receive(:describe_endpoint).and_return(status("Failed", "image pull error"))

      expect { endpoint.wait_for_endpoint }.to raise_error(Ltr::DeployError, "Endpoint failed: image pull error")
    end

    it "raises on a status it does not know" do
      allow(sagemaker_client).to receive(:describe_endpoint).and_return(status("OutOfService"))

      expect { endpoint.wait_for_endpoint }.to raise_error(Ltr::DeployError, "Unexpected status: OutOfService")
    end

    it "raises a timeout when the endpoint never becomes ready" do
      allow(sagemaker_client).to receive(:describe_endpoint).and_return(status("Creating"))

      expect { endpoint.wait_for_endpoint(attempts: 2, interval: 1) }
        .to raise_error(Ltr::DeployError, "Timeout waiting for endpoint 'my-model-endpoint' to be ready")
    end

    it "does not sleep after the last attempt" do
      allow(sagemaker_client).to receive(:describe_endpoint).and_return(status("Creating"))

      expect { endpoint.wait_for_endpoint(attempts: 2, interval: 1) }.to raise_error(/Timeout/)

      expect(endpoint).to have_received(:sleep).once
    end
  end
end
