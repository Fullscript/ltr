# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Optimize::OptimizePipeline do
  let(:sample_dataframe) do
    Rover::DataFrame.new(
      qid: [1, 1, 1, 2, 2, 2, 3, 3, 3, 4, 4, 4],
      feature1: [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1.0, 1.1, 1.2],
      feature2: [1.1, 1.2, 1.3, 1.4, 1.5, 1.6, 1.7, 1.8, 1.9, 2.0, 2.1, 2.2],
      feature3: [2.1, 2.2, 2.3, 2.4, 2.5, 2.6, 2.7, 2.8, 2.9, 3.0, 3.1, 3.2],
      feature4: [3.1, 3.2, 3.3, 3.4, 3.5, 3.6, 3.7, 3.8, 3.9, 4.0, 4.1, 4.2],
      label: [0, 1, 0, 0, 1, 0, 1, 0, 0, 0, 2, 0],
      split: %w[train train train train train train val val val test test test]
    )
  end

  let(:standardized_dataframe) do
    sample_dataframe
  end

  let(:ssm_config) do
    {
      "enabled" => true,
      "all_features_param_path" => "/ltr/optimization/all_features",
      "feature_store_features_param_path" => "/ltr/optimization/feature_store_features",
      "hyperparameters_param_path" => "/ltr/optimization/hyperparameters",
    }
  end

  let(:config_content) do
    {
      "model" => { "hyperparameters" => { "learning_rate" => 0.1 } },
      "search_time_features" => %w[feature1 feature2],
      "feature_store" => { "features" => %w[feature3 feature4] },
      "training" => { "modelling_dataset_path" => "/path/to/dataset.csv", "early_stopping_split" => "val" },
      "optimization" => {
        "split" => "val",
        "metric_to_optimize" => "ndcg",
        "complexity_penalty" => 0.01,
        "min_features" => 1,
        "hyperparameter_search_space" => {
          "learning_rate" => { "min" => 0.01, "max" => 0.1 },
          "max_depth" => { "min" => 3, "max" => 8 },
          "n_estimators" => { "min" => 10, "max" => 200 },
        },
      },
      "ssm" => ssm_config,
    }
  end

  let(:config_file) { Tempfile.new(["config", ".yml"]) }

  let(:config) do
    config_file.write(config_content.to_yaml)
    config_file.close
    Ltr::ConfigLoader.new(base_config_path: config_file.path, validate: false)
  end

  let(:optimized_features) { { search_time_features: %w[feature1], feature_store_features: %w[feature3] } }
  let(:optimized_hyperparameters) { { "learning_rate" => 0.1, "max_depth" => 5 } }
  let(:ssm_hyperparameters) { { "learning_rate" => 0.05, "max_depth" => 8, "n_estimators" => 200 } }

  before do
    allow(Ltr::Data::DatasetLoader).to receive(:load).with(config).and_return(sample_dataframe)
    allow(Ltr::Optimize::OptimizeFeatures).to receive(:call).and_return(optimized_features)
    allow(Ltr::Optimize::OptimizeHyperparameters).to receive(:call).and_return(optimized_hyperparameters)
    allow(config).to receive(:search_time_features=)
    allow(config).to receive(:feature_store_features=)
    allow(config).to receive(:optimized_features=)
    allow(config).to receive(:hyperparameters=)
    allow(config).to receive(:save!).and_call_original
    allow(Ltr::Optimize::UpdateConfig).to receive(:call)
    allow(Ltr::Ssm::Saver).to receive(:call)
    allow(Ltr::Ssm::Loader).to receive(:call).and_return({ hyperparameters: ssm_hyperparameters })
    allow(Ltr.config.logger).to receive(:info)
  end

  after { config_file.close! }

  def allow_real_config_and_ssm_writes
    ssm_client = Aws::SSM::Client.new(stub_responses: true)
    allow(Aws::SSM::Client).to receive(:new).with(http_read_timeout: 0.5).and_return(ssm_client)
    %i[search_time_features= feature_store_features= optimized_features= hyperparameters=].each do |setter|
      allow(config).to receive(setter).and_call_original
    end
    allow(Ltr::Optimize::UpdateConfig).to receive(:call).and_call_original
    allow(Ltr::Ssm::Saver).to receive(:call).and_call_original
    ssm_client
  end

  def ssm_writes(ssm_client)
    ssm_client.api_requests
      .select { |request| request[:operation_name] == :put_parameter }
      .to_h { |request| [request[:params][:name], JSON.parse(request[:params][:value])] }
  end

  describe "#call" do
    context "with valid dataset" do
      it "writes the newly optimized values to the config file and to SSM", :aws_ssm do
        ssm_client = allow_real_config_and_ssm_writes

        result = Ltr::Optimize::OptimizePipeline.call(config)

        expect(result).to be_a(Ltr::PipelineResult)
        expect(result[:ssm_saved]).to be(true)
        expect(Ltr::Optimize::OptimizeHyperparameters).to have_received(:call)
          .with(kind_of(Ltr::Optimize::OptimizationDataset), config, features: %w[feature1 feature3])

        saved_config = Ltr::ConfigLoader.new(base_config_path: config_file.path, validate: false)
        expect(saved_config.optimized_features).to eq(%w[feature1 feature3])
        expect(saved_config.search_time_features).to eq(%w[feature1])
        expect(saved_config.feature_store_features).to eq(%w[feature3])
        expect(saved_config.hyperparameters).to eq({ "learning_rate" => 0.1, "max_depth" => 5 })

        expect(ssm_writes(ssm_client)).to eq({
          "/ltr/optimization/all_features" => %w[feature1 feature3],
          "/ltr/optimization/feature_store_features" => %w[feature3],
          "/ltr/optimization/hyperparameters" => { "learning_rate" => 0.1, "max_depth" => 5 },
        })
      end

      context "when the optimizer keeps no feature store features" do
        let(:optimized_features) { { search_time_features: %w[feature1], feature_store_features: [] } }

        it "writes an empty feature store list to the config file and to SSM", :aws_ssm do
          ssm_client = allow_real_config_and_ssm_writes

          result = Ltr::Optimize::OptimizePipeline.call(config)

          expect(result[:ssm_saved]).to be(true)
          saved_config = Ltr::ConfigLoader.new(base_config_path: config_file.path, validate: false)
          expect(saved_config.feature_store).to include("features" => [])
          expect(ssm_writes(ssm_client)).to include(
            "/ltr/optimization/all_features" => %w[feature1],
            "/ltr/optimization/feature_store_features" => []
          )
        end
      end

      it "hands both optimizers the same dataset", :aws_ssm do
        datasets = []
        allow(Ltr::Optimize::OptimizeFeatures).to receive(:call) do |dataset, _config|
          datasets << dataset
          optimized_features
        end
        allow(Ltr::Optimize::OptimizeHyperparameters).to receive(:call) do |dataset, _config, **|
          datasets << dataset
          optimized_hyperparameters
        end

        Ltr::Optimize::OptimizePipeline.call(config)

        expect(datasets.uniq.size).to eq(1)
        expect(datasets.first.df).to eq(sample_dataframe)
      end

      context "when SSM is disabled" do
        let(:ssm_config) do
          { "enabled" => false }
        end

        it "skips saving to SSM but still updates config" do
          Ltr::Optimize::OptimizePipeline.call(config)

          expect(Ltr::Optimize::OptimizeFeatures).to have_received(:call)
          expect(Ltr::Optimize::OptimizeHyperparameters).to have_received(:call)
          expect(config).to have_received(:search_time_features=).with(optimized_features[:search_time_features])
          expect(config).to have_received(:feature_store_features=).with(optimized_features[:feature_store_features])
          expect(config).to have_received(:hyperparameters=).with(optimized_hyperparameters)
          expect(Ltr::Ssm::Saver).not_to have_received(:call)
        end

        it "skips loading hyperparameters from SSM" do
          Ltr::Optimize::OptimizePipeline.call(config)

          expect(Ltr::Ssm::Loader).not_to have_received(:call)
        end

        it "omits null base values through feature selection and saves the result" do
          config.config["model"]["hyperparameters"] = {
            "early_stopping_rounds" => nil,
            "max_depth" => nil,
            "n_estimators" => 2,
            "objective" => "rank:ndcg",
            "verbose_eval" => false,
          }
          config.config["evaluation"] = { "min_relevance_grade" => 1 }
          config.config["optimization"].merge!(
            "iterations" => 1,
            "n_init" => 1,
            "hyperparameter_search_space" => { "learning_rate" => { "min" => 0.01, "max" => 0.1 } },
            "search_time_features" => %w[feature1 feature2],
            "feature_store_features" => %w[feature3 feature4]
          )
          %i[search_time_features= feature_store_features= optimized_features= hyperparameters=].each do |setter|
            allow(config).to receive(setter).and_call_original
          end
          allow(Ltr::Optimize::UpdateConfig).to receive(:call).and_call_original
          allow(Ltr::Optimize::OptimizeFeatures).to receive(:call).and_call_original
          allow(Ltr::Optimize::OptimizeHyperparameters).to receive(:call).and_call_original

          result = Ltr::Optimize::OptimizePipeline.call(config)

          expect(result[:ssm_saved]).to be(false)
          expect(Ltr::Ssm::Loader).not_to have_received(:call)
          saved = YAML.safe_load_file(config_file.path).dig("model", "hyperparameters")
          expect(saved).to include("n_estimators" => 2, "objective" => "rank:ndcg", "verbose_eval" => false)
          expect(saved).not_to have_key("early_stopping_rounds")
          expect(saved).not_to have_key("max_depth")
        end
      end

      context "when the override file lacks the optimized sections" do
        let(:ssm_config) { { "enabled" => false } }
        let(:override_content) do
          "name: typeahead\nmodel:\n  type: xgboost\n  name: typeahead_model\nssm:\n  enabled: false\n"
        end
        let(:override_file) { Tempfile.new(["override", ".yml"]) }
        let(:override_path) { Pathname.new(override_file.path) }
        let(:added_hyperparameters) { "model:\n  hyperparameters:\n    learning_rate: 0.1\n    max_depth: 5\n" }
        let(:saved_config) { load_config }

        def load_config
          Ltr::ConfigLoader.new(base_config_path: config_file.path, override_config_path: override_file.path, validate: false)
        end

        let(:config) do
          config_file.write(config_content.to_yaml)
          config_file.close
          override_file.write(override_content)
          override_file.close
          load_config
        end

        before do
          allow(config).to receive(:search_time_features=).and_call_original
          allow(config).to receive(:feature_store_features=).and_call_original
          allow(config).to receive(:optimized_features=).and_call_original
          allow(config).to receive(:hyperparameters=).and_call_original
          allow(Ltr::Optimize::UpdateConfig).to receive(:call).and_call_original
        end

        after { override_file.close! }

        it "adds the hyperparameters, search time features, feature store features and optimized features" do
          base_before = File.read(config_file.path)

          Ltr::Optimize::OptimizePipeline.call(config)

          expect(override_path.read).to include(added_hyperparameters)
          expect(saved_config.hyperparameters).to eq({ "learning_rate" => 0.1, "max_depth" => 5 })
          expect(saved_config.search_time_features).to eq(%w[feature1])
          expect(saved_config.feature_store_features).to eq(%w[feature3])
          expect(saved_config.optimized_features).to eq(%w[feature1 feature3])
          expect(File.read(config_file.path)).to eq(base_before)
        end

        context "when the override has the feature lists but no hyperparameters" do
          let(:override_content) do
            "name: catalog\nmodel:\n  type: xgboost\n  name: catalog_model\nsearch_time_features:\n  - old1\n" \
              "feature_store:\n  features:\n    - old2\nssm:\n  enabled: false\n"
          end

          it "adds the hyperparameters and replaces the feature lists" do
            Ltr::Optimize::OptimizePipeline.call(config)

            expect(override_path.read).to include(added_hyperparameters)
            expect(saved_config.hyperparameters).to eq({ "learning_rate" => 0.1, "max_depth" => 5 })
            expect(saved_config.search_time_features).to eq(%w[feature1])
            expect(saved_config.feature_store_features).to eq(%w[feature3])
          end
        end

        it "leaves nothing for a later save! to write" do
          Ltr::Optimize::OptimizePipeline.call(config)
          written = override_path.read

          config.save!

          expect(override_path.read).to eq(written)
        end
      end

      context "when ssm.enabled is the string true" do
        let(:ssm_config) do
          { "enabled" => "true" }
        end

        it "skips saving to SSM and loading hyperparameters from SSM" do
          result = Ltr::Optimize::OptimizePipeline.call(config)

          expect(result[:ssm_saved]).to be(false)
          expect(Ltr::Ssm::Saver).not_to have_received(:call)
          expect(Ltr::Ssm::Loader).not_to have_received(:call)
        end
      end

      context "when SSM hyperparameters are loaded successfully", :aws_ssm do
        it "loads hyperparameters from SSM before optimization" do
          Ltr::Optimize::OptimizePipeline.call(config)

          expect(Ltr::Ssm::Loader).to have_received(:call).with(config, load_hyperparameters: true)
          expect(config).to have_received(:hyperparameters=).with(ssm_hyperparameters)
          expect(Ltr::Optimize::OptimizeFeatures).to have_received(:call)
        end

        it "applies SSM values only for searched keys before feature selection" do
          config.optimization.fetch("hyperparameter_search_space").delete("n_estimators")
          config.hyperparameters.merge!("n_estimators" => 10, "lambdarank_num_pair_per_sample" => 8)
          ssm_hyperparameters["gamma"] = 1
          allow(config).to receive(:hyperparameters=).and_call_original
          selected_hyperparameters = nil
          allow(Ltr::Optimize::OptimizeFeatures).to receive(:call) do |_dataset, cfg|
            selected_hyperparameters = cfg.hyperparameters.dup
            optimized_features
          end

          Ltr::Optimize::OptimizePipeline.call(config)

          expect(selected_hyperparameters).to eq({
            "lambdarank_num_pair_per_sample" => 8,
            "learning_rate" => 0.05,
            "max_depth" => 8,
            "n_estimators" => 10,
          })
        end

        it "normalizes config and SSM keys before applying searched overrides" do
          config.hyperparameters[:learning_rate] = 0.08
          ssm_hyperparameters[:max_depth] = ssm_hyperparameters.delete("max_depth")

          Ltr::Optimize::OptimizePipeline.call(config)

          expect(config).to have_received(:hyperparameters=).with(ssm_hyperparameters.transform_keys(&:to_s))
        end

        it "warns about ignored SSM keys and logs the applied count for optimization" do
          config.optimization.fetch("hyperparameter_search_space").delete("n_estimators")
          config.hyperparameters["n_estimators"] = 10
          ssm_hyperparameters["gamma"] = 1
          allow(Ltr.config.logger).to receive(:warn)

          Ltr::Optimize::OptimizePipeline.call(config)

          expect(Ltr.config.logger).to have_received(:warn).with("Ignored SSM hyperparameters outside the search space: n_estimators: ssm=200 config=10, gamma: ssm=1 config=(not set)")
          expect(Ltr.config.logger).to have_received(:info).with("Applied 2 SSM hyperparameters")
        end
      end

      context "when SSM returns null hyperparameters", :aws_ssm do
        it "sets nil when SSM returns null" do
          allow(Ltr::Ssm::Loader).to receive(:call).and_return({ hyperparameters: nil })

          Ltr::Optimize::OptimizePipeline.call(config)

          expect(config).to have_received(:hyperparameters=).with(nil)
        end
      end

      context "when SSM hyperparameters are not found", :aws_ssm do
        before do
          allow(Ltr::Ssm::Loader).to receive(:call).and_raise(
            Aws::SSM::Errors::ParameterNotFound.new(nil, "Parameter not found")
          )
        end

        it "falls back to config hyperparameters and continues optimization" do
          Ltr::Optimize::OptimizePipeline.call(config)

          expect(Ltr::Ssm::Loader).to have_received(:call).with(config, load_hyperparameters: true)
          expect(config).not_to have_received(:hyperparameters=).with(ssm_hyperparameters)
          expect(Ltr::Optimize::OptimizeFeatures).to have_received(:call)
          expect(Ltr::Optimize::OptimizeHyperparameters).to have_received(:call)
        end
      end

      context "when a base hyperparameter is null", :aws_ssm do
        let(:config_content) do
          super().merge(
            "model" => {
              "hyperparameters" => {
                "early_stopping_rounds" => nil,
                "n_estimators" => 2,
                "objective" => "rank:ndcg",
                "verbose_eval" => false,
              },
            },
            "evaluation" => { "min_relevance_grade" => 1 },
            "optimization" => {
              "metric_to_optimize" => "ndcg",
              "iterations" => 1,
              "n_init" => 1,
              "hyperparameter_search_space" => { "learning_rate" => { "min" => 0.01, "max" => 0.1 } },
            }
          )
        end

        it "saves the optimized result to YAML and SSM" do
          ssm_client = allow_real_config_and_ssm_writes
          ssm_client.stub_responses(:get_parameter, parameter: { value: { "learning_rate" => 0.05 }.to_json })
          allow(Ltr::Ssm::Loader).to receive(:call).and_call_original
          allow(Ltr::Optimize::OptimizeHyperparameters).to receive(:call).and_call_original

          result = Ltr::Optimize::OptimizePipeline.call(config)

          expect(result[:ssm_saved]).to be(true)
          saved = ssm_writes(ssm_client).fetch("/ltr/optimization/hyperparameters")
          expect(saved).to match({
            "learning_rate" => be_between(0.01, 0.1),
            "n_estimators" => 2,
            "objective" => "rank:ndcg",
            "verbose_eval" => false,
          })
          expect(YAML.safe_load_file(config_file.path).dig("model", "hyperparameters")).to eq(saved)
        end
      end
    end

    context "with missing required columns" do
      context "when qid column is missing" do
        it "raises when qid column is missing" do
          allow(Ltr::Data::DatasetLoader).to receive(:load).with(config).and_raise(
            Ltr::InvalidDatasetError,
            "Missing required columns: qid. Required: qid, label, split"
          )

          expect {
            Ltr::Optimize::OptimizePipeline.call(config)
          }.to raise_error(Ltr::InvalidDatasetError, /Missing required columns: qid/)
          expect(Ltr::Optimize::OptimizeFeatures).not_to have_received(:call)
          expect(Ltr::Optimize::OptimizeHyperparameters).not_to have_received(:call)
          expect(config).not_to have_received(:search_time_features=)
          expect(config).not_to have_received(:feature_store_features=)
          expect(config).not_to have_received(:hyperparameters=)
          expect(config).not_to have_received(:save!)
          expect(Ltr::Ssm::Saver).not_to have_received(:call)
        end
      end
    end

    context "when OptimizeFeatures fails", :aws_ssm do
      it "propagates errors from OptimizeFeatures" do
        allow(Ltr::Optimize::OptimizeFeatures).to receive(:call).and_raise(StandardError.new("Optimization failed"))

        expect {
          Ltr::Optimize::OptimizePipeline.call(config)
        }.to raise_error(StandardError, "Optimization failed")

        expect(config).not_to have_received(:search_time_features=)
        expect(config).not_to have_received(:feature_store_features=)
        expect(config).to have_received(:hyperparameters=).with(ssm_hyperparameters).once
        expect(config).not_to have_received(:hyperparameters=).with(optimized_hyperparameters)
        expect(config).not_to have_received(:save!)
        expect(Ltr::Ssm::Saver).not_to have_received(:call)
      end
    end
  end
end
