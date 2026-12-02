# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Deploy::SagemakerDeployer do
  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      s3_region: "us-east-1",
      deploy: {
        "sagemaker_bucket" => "some-bucket",
        "execution_role" => "arn:aws:iam::123456789012:role/sagemaker-exec",
        "instance_type" => "ml.m5.large",
        "instance_count" => 1,
      },
      model_name: "my-model",
      all_features: %i[f1 f2],
      feature_store: nil
    )
  end

  let(:booster) { instance_double(XGBoost::Booster, set_attr: nil) }
  let(:deployer) { described_class.new(config: config, booster: booster) }
  let(:tarball_path) { "/tmp/model.tar.gz" }
  let(:packager) do
    instance_double(
      Ltr::Deploy::ModelPackager,
      package_model_and_code: tarball_path, upload_model_tarball: nil, model_s3_uri: "s3://some-bucket/model.tar.gz"
    )
  end
  let(:endpoint_info) do
    {
      endpoint_name: "ltr-my-model-endpoint",
      endpoint_arn: "arn:aws:sagemaker:region:acct:endpoint/ltr-my-model-endpoint",
      status: "InService",
      creation_time: Time.utc(2024, 1, 1, 12, 0, 0),
      last_modified_time: Time.utc(2024, 1, 1, 12, 10, 0),
    }
  end
  let(:endpoint) do
    instance_double(
      Ltr::Deploy::SagemakerEndpoint,
      create_model: nil, create_endpoint_config: nil, create_or_update_endpoint: nil, wait_for_endpoint: nil,
      get_endpoint_info: endpoint_info
    )
  end

  let(:transform_steps) { [{ "feature" => "view_count", "transform" => "log1p" }] }
  let(:one_hot_columns) { ["brand_acme"] }

  before do
    allow(Ltr::Features::TransformStore).to receive(:read_dataset)
      .and_return("feature_transforms" => transform_steps, "one_hot_columns" => one_hot_columns)
    allow(Ltr::Deploy::ModelPackager).to receive(:new).and_return(packager)
    allow(Ltr::Deploy::SagemakerEndpoint).to receive(:new).and_return(endpoint)
  end

  describe "#call" do
    it "raises for an unsupported region before it packages or uploads anything" do
      allow(config).to receive(:s3_region).and_return("eu-west-9")
      allow(Ltr::Deploy::SagemakerEndpoint).to receive(:new).and_call_original

      expect { deployer.call }.to raise_error(/Unsupported region: eu-west-9/)

      expect(packager).not_to have_received(:package_model_and_code)
      expect(packager).not_to have_received(:upload_model_tarball)
    end

    it "stores the feature transform steps and the one-hot column names from training in the model before it packages it" do
      deployer.call

      expect(booster).to have_received(:set_attr).with(feature_transforms: JSON.generate(transform_steps)).ordered
      expect(booster).to have_received(:set_attr).with(one_hot_columns: JSON.generate(one_hot_columns)).ordered
      expect(packager).to have_received(:package_model_and_code).ordered
    end

    it "runs the deployment steps in order and returns endpoint info" do
      result = deployer.call

      expect(packager).to have_received(:package_model_and_code).ordered
      expect(packager).to have_received(:upload_model_tarball).with(tarball_path).ordered
      expect(endpoint).to have_received(:create_model).ordered
      expect(endpoint).to have_received(:create_endpoint_config).ordered
      expect(endpoint).to have_received(:create_or_update_endpoint).ordered
      expect(endpoint).to have_received(:wait_for_endpoint).ordered
      expect(endpoint).to have_received(:get_endpoint_info).ordered
      expect(result).to eq(endpoint_info)
    end

    it "gives the endpoint deploy.execution_role as its role" do
      deployer.call

      expect(Ltr::Deploy::SagemakerEndpoint).to have_received(:new)
        .with(hash_including(role_arn: "arn:aws:iam::123456789012:role/sagemaker-exec"))
    end

    it "gives the endpoint the model location from the packager" do
      deployer.call

      expect(Ltr::Deploy::SagemakerEndpoint).to have_received(:new)
        .with(hash_including(region: "us-east-1", model_s3_uri: "s3://some-bucket/model.tar.gz", endpoint_name: "my-model-endpoint"))
    end

    it "propagates errors and halts subsequent steps" do
      allow(endpoint).to receive(:wait_for_endpoint).and_raise("Timeout waiting for endpoint")

      expect { deployer.call }.to raise_error(RuntimeError, "Timeout waiting for endpoint")

      expect(packager).to have_received(:upload_model_tarball).with(tarball_path)
      expect(endpoint).to have_received(:create_model)
      expect(endpoint).to have_received(:create_endpoint_config)
      expect(endpoint).to have_received(:create_or_update_endpoint)
      expect(endpoint).not_to have_received(:get_endpoint_info)
    end
  end

  describe "features packaged with the model" do
    before do
      allow(Ltr::Ssm::Loader).to receive(:call).and_return({ all_features: %w[ssm_f1 ssm_f2] })
    end

    def config_with_ssm(enabled)
      instance_double(
        Ltr::ConfigLoader,
        s3_region: "us-east-1",
        deploy: {
          "sagemaker_bucket" => "some-bucket",
          "execution_role" => "arn:aws:iam::123456789012:role/sagemaker-exec",
          "instance_type" => "ml.m5.large",
          "instance_count" => 1,
        },
        model_name: "my-model",
        all_features: %i[f1 f2],
        feature_store: nil,
        ssm_enabled?: enabled
      )
    end

    def packaged_features(config)
      captured_features = nil
      allow(Ltr::Deploy::ModelPackager).to receive(:new) do |**options|
        captured_features = options.fetch(:features)
        packager
      end

      described_class.new(config: config, booster: booster).call
      captured_features.call
    end

    it "packages the SSM feature list when ssm.enabled is the boolean true" do
      expect(packaged_features(config_with_ssm(true))).to eq(%w[ssm_f1 ssm_f2])
    end

    it "packages the YAML feature list when ssm.enabled is the string true" do
      expect(packaged_features(config_with_ssm(false))).to eq(%i[f1 f2])
      expect(Ltr::Ssm::Loader).not_to have_received(:call)
    end
  end

  describe "feature store integration" do
    context "when feature store include_in_deployment is disabled" do
      let(:config_without_feature_store) do
        instance_double(
          Ltr::ConfigLoader,
          s3_region: "us-east-1",
          deploy: {
            "sagemaker_bucket" => "some-bucket",
            "execution_role" => "arn:aws:iam::123456789012:role/sagemaker-exec",
            "instance_type" => "ml.m5.large",
            "instance_count" => 1,
          },
          model_name: "my-model",
          all_features: %i[f1 f2],
          feature_store: {
            "include_in_deployment" => false,
            "features" => ["cosine_similarity"],
          }
        )
      end

      let(:deployer_without_feature_store) { described_class.new(config: config_without_feature_store, booster: booster) }

      it "does not generate feature store data" do
        allow(Ltr::Deploy::FeatureStoreDeployer).to receive(:call)

        deployer_without_feature_store.call

        expect(Ltr::Deploy::FeatureStoreDeployer).not_to have_received(:call)
      end
    end
  end
end

RSpec.describe Ltr::Deploy::SagemakerDeployer, "when preparing the feature store" do
  include_context "tmp_file_helper"

  let(:config) do
    write_file("deploy.yml", {
      "model" => { "name" => "test-model" },
      "deploy" => {
        "sagemaker_bucket" => "test-bucket",
        "execution_role" => "arn:aws:iam::123456789012:role/sagemaker-exec",
      },
      "dataset_builder" => { "doc_id_field" => "product_id" },
      "feature_store" => { "include_in_deployment" => true, "features" => ["view_count"] },
      "training" => { "modelling_dataset_path" => "dataset.csv", "s3_region" => "us-east-1" },
    }.to_yaml)
    Ltr::ConfigLoader.new(base_config_path: "deploy.yml")
  end
  let(:booster) do
    data = XGBoost::DMatrix.new([[0.0], [1.0]], label: [0, 1])
    XGBoost.train({ objective: "reg:squarederror", nthread: 1 }, data, num_boost_round: 1)
  end

  it "reports a missing dataset to the host and re-raises the same error" do
    Ltr::Features::TransformStore.write_dataset(config, [], [])
    reports = []
    Ltr.configure { |settings| settings.error_reporter = ->(error, context) { reports << [error, context] } }

    expect { described_class.call(config: config, booster: booster) }
      .to raise_error(Ltr::InvalidDatasetError, "Dataset file not found: #{Ltr.config.root.join("dataset.csv")}") { |error|
        expect(reports).to eq([[error, { message: "Error while deploying feature store data" }]])
      }
  end

  it "uploads the feature store only in the model archive", :aws_s3, :aws_sagemaker do
    Ltr::Features::TransformStore.write_dataset(config, [], [])
    write_file("dataset.csv", "product_id,view_count\np1,12\n")
    s3 = Aws::S3::Client.new(stub_responses: true)
    s3.stub_responses(:put_object, ->(request) {
      File.binwrite("uploaded-model.tar.gz", request.params.fetch(:body).read)
      {}
    })
    Ltr.configure { |settings| settings.s3_client_builder = -> { s3 } }
    sagemaker = Aws::SageMaker::Client.new(stub_responses: true)
    sagemaker.stub_responses(:describe_endpoint, ->(_request) {
      config_name = sagemaker.api_requests.find { |request| request[:operation_name] == :create_endpoint_config }
        .fetch(:params).fetch(:endpoint_config_name)
      sagemaker.stub_data(:describe_endpoint, endpoint_status: "InService", endpoint_config_name: config_name)
    })
    allow(Aws::SageMaker::Client).to receive(:new).with(region: "us-east-1").and_return(sagemaker)

    expect(described_class.call(config: config, booster: booster)[:status]).to eq("InService")
    expect(s3.api_requests.map { |request| request[:params][:key] })
      .to contain_exactly(match(%r{\Altr/models/test-model-\d+/model\.tar\.gz\z}))
    archive_entry, status = Open3.capture2("tar", "-xzOf", "uploaded-model.tar.gz", "code/feature_store.json")
    expect(status).to be_success
    expect(JSON.parse(archive_entry)).to eq("view_count" => { "p1" => 12.0 })
  end
end
