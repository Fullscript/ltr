# frozen_string_literal: true

require "spec_helper"
require "open3"
require "rbconfig"

RSpec.describe "optional dependencies" do
  let(:root) { File.expand_path("../..", __dir__) }

  def ruby_output(code)
    output, error, status = Open3.capture3(RbConfig.ruby, "-I", File.join(root, "lib"), "-e", code, chdir: root)
    expect(status).to be_success, error
    output.strip
  end

  def without_gem(gem_name, *constants)
    constants.each { |constant| hide_const(constant) }
    allow(Ltr::OptionalDependency).to receive(:gem).and_call_original
    allow(Ltr::OptionalDependency).to receive(:gem).with(gem_name, any_args).and_raise(LoadError, "cannot load such file -- #{gem_name}")
  end

  def expect_missing(gem_name, &call)
    expect(&call).to raise_error(Ltr::MissingDependencyError, /gem "#{gem_name}"/)
  end

  it "does not load the optional gems on require \"ltr\"" do
    loaded = ruby_output(<<~RUBY)
      require "ltr"
      puts %w[Aws::S3 Aws::SageMaker Aws::SageMakerRuntime Aws::SSM SQLite3 OpenSearch].select { |name| Object.const_defined?(name) }.inspect
    RUBY

    expect(loaded).to eq("[]")
  end

  it "does not list the optional gems as runtime dependencies" do
    gemspec = Dir.chdir(root) { Gem::Specification.load("ltr.gemspec") }
    runtime = gemspec.runtime_dependencies.map(&:name)

    expect(runtime).not_to include(*Ltr::OptionalDependency::GEMS.keys)
  end

  describe "with a gem missing" do
    let(:ssm_config) do
      {
        "enabled" => true,
        "all_features_param_path" => "/ltr/all_features",
        "feature_store_features_param_path" => "/ltr/feature_store_features",
        "hyperparameters_param_path" => "/ltr/hyperparameters",
      }
    end
    let(:ssm_loader_config) { instance_double(Ltr::ConfigLoader, ssm: ssm_config) }

    it "names opensearch-ruby from a UBI data load, not a NameError from the retry rescue" do
      without_gem("opensearch-ruby", "OpenSearch", "Faraday")
      config = instance_double(
        Ltr::ConfigLoader,
        query_id_field: "query_id",
        dataset_builder: { "conversion_rate_targets" => [{ "name" => "ctr", "numerator" => "view_count", "weight" => 1.0, "nu" => 1.0 }] },
        config: { "dataset_builder" => { "conversion_rate_targets" => [{ "name" => "ctr", "numerator" => "view_count", "weight" => 1.0, "nu" => 1.0 }] } },
        ubi_data_loader: { "opensearch" => { "url" => "http://localhost:9200" }, "index" => { "events" => "ubi_events", "queries" => "ubi_queries" } }
      )

      expect_missing("opensearch-ruby") do
        Ltr::DatasetAggregation::UbiDataLoader.call(config, start_date: Date.new(2026, 1, 1), end_date: Date.new(2026, 1, 2), n_events: 1)
      end
    end

    it "names sqlite3 when the staging database opens" do
      without_gem("sqlite3", "SQLite3")
      config = instance_double(
        Ltr::ConfigLoader,
        seed: 1967,
        dataset_aggregation: { "sqlite" => {} },
        debug_mode?: false,
        hit_ids_field: "query_response_hit_ids",
        query_id_field: "query_id",
        doc_id_field: "doc_id",
        dataset_builder: { "additional_qid_fields" => [], "conversion_rate_targets" => [{ "name" => "ctr", "numerator" => "view_count", "weight" => 1.0, "nu" => 1.0 }] }
      )
      staging = Ltr::DatasetAggregation::SqliteStaging.new(Ltr::DatasetAggregation::DatasetBuilder::Context.build(config))

      expect_missing("sqlite3") { staging.db }
      staging.cleanup!
    end

    it "names aws-sdk-s3 from the default S3 client" do
      without_gem("aws-sdk-s3", "Aws")

      expect_missing("aws-sdk-s3") { Ltr::Configuration.new.s3_client }
    end

    it "names aws-sdk-ssm from loading SSM parameters" do
      without_gem("aws-sdk-ssm", "Aws")

      expect_missing("aws-sdk-ssm") { Ltr::Ssm::Loader.call(ssm_loader_config, load_hyperparameters: true) }
    end

    it "names aws-sdk-ssm from saving SSM parameters" do
      without_gem("aws-sdk-ssm", "Aws")
      config = instance_double(
        Ltr::ConfigLoader, all_features: %w[a], feature_store_features: %w[b], hyperparameters: { "max_depth" => 6 }, ssm: ssm_config
      )

      expect_missing("aws-sdk-ssm") { Ltr::Ssm::Saver.call(config) }
    end

    it "names aws-sdk-ssm from the optimize pipeline, not a NameError from the ParameterNotFound rescue" do
      without_gem("aws-sdk-ssm", "Aws")
      config = instance_double(Ltr::ConfigLoader, ssm_enabled?: true, modelling_dataset_path: "/path/to/dataset.csv")
      allow(Ltr::Data::DatasetLoader).to receive(:load).with(config).and_return(Rover::DataFrame.new)
      allow(Ltr.config.logger).to receive(:info)

      expect_missing("aws-sdk-ssm") { Ltr::Optimize::OptimizePipeline.call(config) }
    end

    it "names aws-sdk-sagemaker from creating an endpoint, not a NameError from the ServiceError rescue" do
      without_gem("aws-sdk-sagemaker", "Aws")

      expect_missing("aws-sdk-sagemaker") do
        Ltr::Deploy::SagemakerEndpoint.new(
          region: "us-east-1", role_arn: "arn", deploy_config: {}, stamped_model_name: "m", endpoint_config_name: "c",
          endpoint_name: "e", model_s3_uri: "s3://b/k"
        ).create_or_update_endpoint
      end
    end

    it "names aws-sdk-sagemakerruntime from an inference call" do
      without_gem("aws-sdk-sagemakerruntime", "Aws")
      config = instance_double(Ltr::ConfigLoader, model_name: "ltr", inference: {})

      expect_missing("aws-sdk-sagemakerruntime") { Ltr::Inference::SagemakerClient.call({ "items" => [] }, config) }
    end
  end
end
