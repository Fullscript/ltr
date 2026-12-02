# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::PipelineTask do
  let(:config) { instance_double(Ltr::ConfigLoader) }
  let(:logger) { instance_double(Logger) }
  let(:info_messages) { [] }
  let(:env_config) { nil }

  before do
    allow(Ltr.config).to receive(:logger).and_return(logger)
    allow(logger).to receive(:info) { |message| info_messages << message }
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("LTR_CONFIG").and_return(env_config)
    allow(Ltr::ConfigLoader).to receive(:new).and_return(config)
  end

  describe "config resolution" do
    let(:result) { Ltr::PipelineResult.new(rows: 1, dataset_path: "tmp/ltr/dataset.csv") }

    before { allow(Ltr::DatasetAggregation::DatasetPipeline).to receive(:call).and_return(result) }

    it "refuses to run without a path or LTR_CONFIG" do
      expect { described_class.call(:aggregate) }.to raise_error(ArgumentError, /ltr:aggregate needs a config path/)

      expect(Ltr::ConfigLoader).not_to have_received(:new)
      expect(Ltr::DatasetAggregation::DatasetPipeline).not_to have_received(:call)
    end

    it "uses a single argument as the whole config" do
      described_class.call(:aggregate, base_config_path: "config/ltr/catalog.yml")

      expect(Ltr::ConfigLoader).to have_received(:new)
        .with(base_config_path: "config/ltr/catalog.yml", override_config_path: nil)
      expect(Ltr::DatasetAggregation::DatasetPipeline).to have_received(:call).with(config)
    end

    it "uses a single argument in the override slot as the whole config too" do
      described_class.call(:aggregate, override_config_path: "config/ltr/catalog.yml")

      expect(Ltr::ConfigLoader).to have_received(:new)
        .with(base_config_path: "config/ltr/catalog.yml", override_config_path: nil)
    end

    it "treats blank paths as absent" do
      expect { described_class.call(:aggregate, base_config_path: "", override_config_path: "") }
        .to raise_error(ArgumentError, /needs a config path/)
    end

    context "when LTR_CONFIG is set" do
      let(:env_config) { "config/ltr/from_env.yml" }

      it "uses LTR_CONFIG alone as the whole config" do
        described_class.call(:aggregate)

        expect(Ltr::ConfigLoader).to have_received(:new)
          .with(base_config_path: "config/ltr/from_env.yml", override_config_path: nil)
      end

      it "uses LTR_CONFIG as the base and a single argument as the override" do
        described_class.call(:aggregate, base_config_path: "config/ltr/catalog.yml")

        expect(Ltr::ConfigLoader).to have_received(:new)
          .with(base_config_path: "config/ltr/from_env.yml", override_config_path: "config/ltr/catalog.yml")
      end

      it "ignores LTR_CONFIG when both arguments are given" do
        described_class.call(:aggregate, base_config_path: "config/ltr/base.yml", override_config_path: "config/ltr/catalog.yml")

        expect(Ltr::ConfigLoader).to have_received(:new)
          .with(base_config_path: "config/ltr/base.yml", override_config_path: "config/ltr/catalog.yml")
      end
    end

    context "when LTR_CONFIG is blank" do
      let(:env_config) { "" }

      it "refuses to run without a path" do
        expect { described_class.call(:aggregate) }.to raise_error(ArgumentError, /needs a config path/)
      end
    end
  end

  describe "aggregate" do
    let(:result) { Ltr::PipelineResult.new(rows: 1234, dataset_path: "tmp/ltr/dataset.csv") }

    before { allow(Ltr::DatasetAggregation::DatasetPipeline).to receive(:call).with(config).and_return(result) }

    it "returns the pipeline result and logs the row count and dataset path" do
      expect(described_class.call("aggregate", base_config_path: "config/ltr/base.yml")).to be(result)
      expect(info_messages).to include("ltr:aggregate wrote 1234 rows to tmp/ltr/dataset.csv")
    end
  end

  describe "optimize" do
    let(:result) do
      Ltr::PipelineResult.new(
        features: { search_time_features: ["bm25"], feature_store_features: ["popularity"] },
        hyperparameters: { "max_depth" => 6 },
        ssm_saved: false
      )
    end

    before { allow(Ltr::Optimize::OptimizePipeline).to receive(:call).with(config).and_return(result) }

    it "logs the chosen features and hyperparameters" do
      described_class.call(:optimize, base_config_path: "config/ltr/base.yml")

      expect(info_messages).to include(
        'ltr:optimize search_time_features: ["bm25"]',
        'ltr:optimize feature_store_features: ["popularity"]',
        "ltr:optimize hyperparameters: #{{ "max_depth" => 6 }.inspect}"
      )
    end
  end

  describe "train" do
    let(:metrics) { { ndcg: 0.42 } }
    let(:result) do
      Ltr::PipelineResult.new(
        metrics: metrics,
        deployed: false,
        deployment: deployment,
        local_deployment: local_deployment
      )
    end

    before { allow(Ltr::Train::ModellingPipeline).to receive(:call).with(config).and_return(result) }

    context "when the score is below the threshold and local deploy is off" do
      let(:deployment) { { deployed: false, reason: :below_threshold, metric: "ndcg", score: 0.42, threshold: 0.5 } }
      let(:local_deployment) { { deployed: false, reason: :not_configured } }

      it "logs the metrics and the reason on each deploy gate" do
        described_class.call(:train, base_config_path: "config/ltr/base.yml")

        expect(info_messages).to include(
          "ltr:train metrics: #{metrics.inspect}",
          "ltr:train sagemaker deploy: deployed=false, reason=below_threshold, metric=ndcg, score=0.42, threshold=0.5",
          "ltr:train local deploy: deployed=false, reason=not_configured"
        )
      end
    end

    context "when the local deploy is below the threshold" do
      let(:deployment) { { deployed: false, reason: :disabled } }
      let(:local_deployment) { { deployed: false, reason: :below_threshold, metric: "ndcg", score: 0.42, threshold: 0.5 } }

      it "logs the metric, score and threshold on the local deploy line" do
        described_class.call(:train, base_config_path: "config/ltr/base.yml")

        expect(info_messages).to include(
          "ltr:train local deploy: deployed=false, reason=below_threshold, metric=ndcg, score=0.42, threshold=0.5"
        )
      end
    end

    context "when both gates deploy" do
      let(:deployment) { { deployed: true, reason: :threshold_met, endpoint: { endpoint_name: "ltr-x" } } }
      let(:local_deployment) { { deployed: true, reason: :local_saved, path: "tmp/ltr/model.ubj" } }

      it "logs the reasons without dumping the endpoint description" do
        described_class.call(:train, base_config_path: "config/ltr/base.yml")

        expect(info_messages).to include(
          "ltr:train sagemaker deploy: deployed=true, reason=threshold_met",
          "ltr:train local deploy: deployed=true, reason=local_saved, path=tmp/ltr/model.ubj"
        )
      end
    end
  end

  it "propagates a pipeline failure" do
    allow(Ltr::Train::ModellingPipeline).to receive(:call).and_raise(Ltr::ConfigurationError, "boom")

    expect { described_class.call(:train, base_config_path: "config/ltr/base.yml") }.to raise_error(Ltr::ConfigurationError, "boom")
  end

  it "rejects an unknown task name" do
    expect { described_class.call(:deploy) }.to raise_error(ArgumentError, /Unknown pipeline task 'deploy'/)
  end
end
