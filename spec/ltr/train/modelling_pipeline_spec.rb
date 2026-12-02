# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Train::ModellingPipeline do
  let(:booster) { instance_double(XGBoost::Booster) }
  let(:df) { instance_double(Rover::DataFrame) }
  let(:endpoint_info) do
    {
      endpoint_name: "ltr-my-model-endpoint",
      endpoint_arn: "arn:aws:sagemaker:region:acct:endpoint/ltr-my-model-endpoint",
      status: "InService",
      creation_time: Time.utc(2024, 1, 1, 12, 0, 0),
      last_modified_time: Time.utc(2024, 1, 1, 12, 10, 0),
    }
  end

  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      deploy: deploy_hash,
      evaluation_split: Ltr::Data::Splits::TEST,
      optimization_split: Ltr::Data::Splits::VAL
    )
  end

  let(:info_messages) { [] }
  let(:debug_messages) { [] }
  let(:warn_messages) { [] }
  let(:logger) { instance_double(Logger) }
  let(:available_splits) { Ltr::Data::Splits::NAMES }

  before do
    allow(Ltr.config).to receive(:logger).and_return(logger)
    allow(logger).to receive(:info) { |message = nil, &blk| info_messages << (message || blk&.call) }
    allow(logger).to receive(:debug) { |&blk| debug_messages << blk&.call }
    allow(logger).to receive(:warn) { |message, &blk| warn_messages << (message || blk&.call) }
    allow(Ltr::Data::Splits).to receive(:names_in).and_return(available_splits)

    allow(config).to receive(:local_deploy_enabled?).and_return(false)
    allow(config).to receive(:local_deploy_path).and_return(nil)

    allow(Ltr::Data::DatasetLoader).to receive(:load).and_return(df)
    allow(Ltr::Train::XgbTrainer).to receive(:call).and_return(booster)
    allow(Ltr::Train::XgbEvaluator).to receive(:call).and_return(evaluator_metrics)
    allow(Ltr::Deploy::SagemakerDeployer).to receive(:call).and_return(endpoint_info)
    allow(Ltr::Deploy::LocalDeployer).to receive(:call).and_return({ path: "/tmp/model.ubj" })
  end

  describe ".call" do
    context "when the reported and optimized splits differ" do
      let(:deploy_hash) { { "enabled" => false } }
      let(:evaluator_metrics) { { "mrr" => 0.8 } }

      it "evaluates the optimization split too and logs the gap" do
        allow(Ltr::Train::XgbEvaluator).to receive(:call)
          .with(config, booster, df: df, split: "test").and_return("mrr" => 0.8)
        allow(Ltr::Train::XgbEvaluator).to receive(:call)
          .with(config, booster, df: df, split: "val").and_return("mrr" => 0.95)

        result = described_class.call(config)

        expect(result[:metrics]).to eq("mrr" => 0.8)
        expect(result[:optimization_split_metrics]).to eq("mrr" => 0.95)
        expect(info_messages.join("\n")).to include("Reported 'test' vs optimized 'val' split: mrr 0.8 vs 0.95 (-0.15)")
      end
    end

    context "when the dataset has no val split" do
      let(:deploy_hash) { { "enabled" => false } }
      let(:evaluator_metrics) { { "mrr" => 0.8 } }
      let(:available_splits) { %w[train test] }

      it "warns that the reported metrics are the ones the optimizer maximized" do
        result = described_class.call(config)

        expect(result[:optimization_split_metrics]).to be_nil
        expect(Ltr::Train::XgbEvaluator).to have_received(:call).once
        expect(warn_messages.join("\n")).to include("Evaluation and optimization both read the 'test' split")
      end
    end

    context "when deployment metric passes the threshold" do
      let(:deploy_hash) { { "enabled" => true, "metric" => "mrr", "minimum_metric_value" => 0.75 } }
      let(:evaluator_metrics) { { "mrr" => 0.8, "ndcg@5" => 0.7 } }

      it "deploys, logs endpoint info at info level" do
        result = described_class.call(config)

        expect(result[:deployed]).to be(true)
        expect(result[:deployment][:reason]).to eq(:threshold_met)
        expect(Ltr::Deploy::SagemakerDeployer).to have_received(:call).with(config: config, booster: booster)

        joined_info = info_messages.join("\n")
        expect(joined_info).to include("mrr=0.8 >= 0.75 → deploying")
        expect(joined_info).to include("Deployment info:")
        expect(joined_info).to include("ltr-my-model-endpoint")

        expect(debug_messages.join("\n")).to include("Result: deployed=true, metric=mrr, threshold=0.75, score=0.8")
      end
    end

    context "when deployment is explicitly disabled" do
      let(:deploy_hash) { { "enabled" => false, "metric" => "mrr", "minimum_metric_value" => 0.7 } }
      let(:evaluator_metrics) { { "mrr" => 0.99 } }

      it "logs disabled and does not deploy" do
        result = described_class.call(config)

        expect(result).to be_a(Ltr::PipelineResult)
        expect(result[:deployed]).to be(false)
        expect(result[:deployment][:reason]).to eq(:disabled)

        expect(Ltr::Deploy::SagemakerDeployer).not_to have_received(:call)

        expect(Ltr::Deploy::LocalDeployer).not_to have_received(:call)

        expect(info_messages.join("\n")).to include("Deployment disabled by config (deploy.enabled=false). Skipping.")
        expect(debug_messages.join("\n")).to include("Deployment inputs:")
      end
    end

    context "when deployment metric fails the threshold" do
      let(:deploy_hash) { { "enabled" => true, "metric" => "mrr", "minimum_metric_value" => 0.9 } }
      let(:evaluator_metrics) { { "mrr" => 0.75, "precision@1" => 0.5 } }

      it "does not deploy and logs the outcome" do
        result = described_class.call(config)

        expect(result[:deployed]).to be(false)
        expect(result[:deployment][:reason]).to eq(:below_threshold)
        expect(Ltr::Deploy::SagemakerDeployer).not_to have_received(:call)

        expect(info_messages.join("\n")).to include("mrr=0.75 < 0.9 → not deploying")
        expect(debug_messages.join("\n")).to include("Result: deployed=false, metric=mrr, threshold=0.9, score=0.75")
      end
    end

    context "when the score equals the threshold" do
      let(:deploy_hash) { { "enabled" => true, "metric" => "mrr", "minimum_metric_value" => 0.8 } }
      let(:evaluator_metrics) { { "mrr" => 0.8 } }

      it "deploys" do
        result = described_class.call(config)

        expect(result[:deployed]).to be(true)
        expect(Ltr::Deploy::SagemakerDeployer).to have_received(:call).with(config: config, booster: booster)
      end
    end

    context "when deployment metric is missing from evaluator output" do
      let(:deploy_hash) { { "enabled" => true, "metric" => "ndcg@10", "minimum_metric_value" => 0.8 } }
      let(:evaluator_metrics) { { "ndcg@5" => 0.75, "mrr" => 0.7 } }

      it "raises with a helpful message and does not deploy" do
        expect { described_class.call(config) }
          .to raise_error(StandardError, /Deploy metric 'ndcg@10' not found/i)

        expect(Ltr::Deploy::SagemakerDeployer).not_to have_received(:call)
      end
    end

    context "when deployment metric is unspecified" do
      let(:deploy_hash) { { "enabled" => true, "minimum_metric_value" => 0.5 } }
      let(:evaluator_metrics) { { "ndcg@5" => 0.81, "mrr" => 0.76 } }

      it "raises indicating the metric is required and lists available metrics" do
        expect { described_class.call(config) }
          .to raise_error(StandardError, /deploy\.metric is required\. Available metrics:/i)

        expect(Ltr::Deploy::SagemakerDeployer).not_to have_received(:call)
      end
    end

    context "when deploy.enabled is not a boolean" do
      let(:deploy_hash) { { "enabled" => "yes", "metric" => "mrr", "minimum_metric_value" => 0.5 } }
      let(:evaluator_metrics) { { "mrr" => 0.8 } }

      it "raises and does not deploy" do
        expect { described_class.call(config) }
          .to raise_error(StandardError, /deploy\.enabled must be true or false \(got "yes"\)/)

        expect(Ltr::Deploy::SagemakerDeployer).not_to have_received(:call)
      end
    end

    context "when deploy.minimum_metric_value is not numeric" do
      let(:deploy_hash) { { "enabled" => true, "metric" => "mrr", "minimum_metric_value" => "high" } }
      let(:evaluator_metrics) { { "mrr" => 0.8 } }

      it "raises and does not deploy" do
        expect { described_class.call(config) }
          .to raise_error(StandardError, /deploy\.minimum_metric_value must be a numeric value \(got "high"\)/)

        expect(Ltr::Deploy::SagemakerDeployer).not_to have_received(:call)
      end
    end

    context "when the evaluator returns nil for the deploy metric" do
      let(:deploy_hash) { { "enabled" => true, "metric" => "mrr", "minimum_metric_value" => 0.5 } }
      let(:evaluator_metrics) { { "mrr" => nil } }

      it "raises and does not deploy" do
        expect { described_class.call(config) }
          .to raise_error(StandardError, /Evaluator returned nil for metric 'mrr'/)

        expect(Ltr::Deploy::SagemakerDeployer).not_to have_received(:call)
      end
    end

    describe "the local deploy and the deploy gate" do
      let(:local_path) { "/tmp/ltr/models/test.ubj" }
      let(:enabled) { false }
      let(:local) { true }
      let(:metric_settings) { { "metric" => "ndcg", "minimum_metric_value" => 0.5 } }
      let(:score) { 0.9 }
      let(:deploy_hash) do
        { "enabled" => enabled, "local" => local, "local_path" => local_path }.merge(metric_settings)
      end
      let(:evaluator_metrics) { { "ndcg" => score } }
      let(:result) { described_class.call(config) }

      before do
        allow(config).to receive(:local_deploy_enabled?).and_return(local)
        allow(config).to receive(:local_deploy_path).and_return(local_path)
      end

      context "when deploy.enabled and deploy.local are both false" do
        let(:local) { false }

        it "skips both deploys" do
          expect(result[:deployment]).to eq({ deployed: false, reason: :disabled })
          expect(result[:local_deployment]).to eq({ deployed: false, reason: :not_configured })
          expect(Ltr::Deploy::LocalDeployer).not_to have_received(:call)
          expect(Ltr::Deploy::SagemakerDeployer).not_to have_received(:call)
        end
      end

      context "when only deploy.local is true and the score is above the minimum" do
        it "saves the model locally and does not call SageMaker" do
          expect(result[:local_deployment]).to eq({ deployed: true, reason: :local_saved, path: "/tmp/model.ubj" })
          expect(Ltr::Deploy::LocalDeployer).to have_received(:call).with(config: config, booster: booster)
          expect(Ltr::Deploy::SagemakerDeployer).not_to have_received(:call)
        end
      end

      context "when only deploy.local is true and the score is below the minimum" do
        let(:score) { 0.42 }

        it "saves no file and returns the below_threshold result" do
          expect(result[:local_deployment]).to eq(
            { deployed: false, reason: :below_threshold, metric: "ndcg", score: 0.42, threshold: 0.5 }
          )
          expect(info_messages).to include("ndcg=0.42 < 0.5 → not saving the model locally")
          expect(Ltr::Deploy::LocalDeployer).not_to have_received(:call)
          expect(Ltr::Deploy::SagemakerDeployer).not_to have_received(:call)
        end
      end

      context "when only deploy.local is true and the score equals the minimum" do
        let(:score) { 0.5 }

        it "saves the model locally" do
          expect(result[:local_deployment]).to eq({ deployed: true, reason: :local_saved, path: "/tmp/model.ubj" })
          expect(Ltr::Deploy::LocalDeployer).to have_received(:call)
        end
      end

      context "when deploy.local is true without a local path" do
        let(:local_path) { "" }

        it "raises a ConfigurationError and does not save the model" do
          expect { result }
            .to raise_error(Ltr::ConfigurationError, /deploy\.local_path is required when deploy\.local is true/)

          expect(Ltr::Deploy::LocalDeployer).not_to have_received(:call)
        end
      end

      context "when deploy.local is true without deploy.metric" do
        let(:metric_settings) { { "minimum_metric_value" => 0.5 } }

        it "raises and does not save the model" do
          expect { result }.to raise_error(StandardError, /deploy\.metric is required/)

          expect(Ltr::Deploy::LocalDeployer).not_to have_received(:call)
        end
      end

      context "when deploy.local is true with a non-numeric minimum" do
        let(:metric_settings) { { "metric" => "ndcg", "minimum_metric_value" => "abc" } }

        it "raises and does not save the model" do
          expect { result }.to raise_error(StandardError, /minimum_metric_value must be a numeric value/)

          expect(Ltr::Deploy::LocalDeployer).not_to have_received(:call)
        end
      end

      context "when both deploys are on and the score is above the minimum" do
        let(:enabled) { true }

        it "runs both deploys" do
          expect(result[:deployment]).to include(deployed: true, reason: :threshold_met)
          expect(result[:local_deployment]).to eq({ deployed: true, reason: :local_saved, path: "/tmp/model.ubj" })
          expect(Ltr::Deploy::SagemakerDeployer).to have_received(:call)
          expect(Ltr::Deploy::LocalDeployer).to have_received(:call)
        end
      end

      context "when both deploys are on and the score is below the minimum" do
        let(:enabled) { true }
        let(:score) { 0.42 }

        it "skips both deploys" do
          expect(result[:deployment]).to include(deployed: false, reason: :below_threshold)
          expect(result[:local_deployment]).to include(deployed: false, reason: :below_threshold)
          expect(Ltr::Deploy::SagemakerDeployer).not_to have_received(:call)
          expect(Ltr::Deploy::LocalDeployer).not_to have_received(:call)
        end
      end

      context "when deploy.enabled is true, deploy.local is false and the score is below the minimum" do
        let(:enabled) { true }
        let(:local) { false }
        let(:score) { 0.42 }

        it "skips SageMaker and reports the local deploy as not configured" do
          expect(result[:deployment]).to include(deployed: false, reason: :below_threshold)
          expect(result[:local_deployment]).to eq({ deployed: false, reason: :not_configured })
          expect(Ltr::Deploy::LocalDeployer).not_to have_received(:call)
        end
      end
    end
  end
end
