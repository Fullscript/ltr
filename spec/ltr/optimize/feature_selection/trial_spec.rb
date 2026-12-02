# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Optimize::FeatureSelection::Trial do
  subject(:trial) do
    described_class.new(
      dataset,
      config,
      hyperparameters: { objective: "rank:ndcg" },
      metric_to_optimize: "ndcg@8",
      evaluation_cache: evaluation_cache,
      nthread: 4
    )
  end

  let(:df) { Rover::DataFrame.new(qid: [1, 1], feature1: [0.1, 0.2], label: [0, 1], split: %w[train train]) }

  let(:dataset) do
    instance_double(
      Ltr::Optimize::OptimizationDataset,
      df: df,
      split_cache: split_cache,
      early_stopping_split: Ltr::Data::Splits::VAL
    )
  end

  let(:config) { instance_double(Ltr::ConfigLoader, seed: 7) }
  let(:evaluation_cache) { instance_double(Ltr::Train::EvaluationCache) }
  let(:model) { instance_double(XGBoost::Booster) }
  let(:dtrain) { instance_double(XGBoost::DMatrix) }
  let(:deval) { instance_double(XGBoost::DMatrix) }

  let(:split_cache) do
    instance_double(Ltr::Data::SplitCache).tap do |double|
      allow(double).to receive(:dmatrix).with("train", anything).and_return(dtrain)
      allow(double).to receive(:dmatrix).with("val", anything).and_return(deval)
    end
  end

  before do
    allow(Ltr::Train::XgbTrainer).to receive(:train_model).and_return(model)
    allow(Ltr::Train::XgbEvaluator).to receive(:evaluate_model).and_return({ "ndcg@8" => 0.42 })
  end

  describe "#call" do
    it "trains on the train split, early-stops on the configured split, and returns the score and booster" do
      expect(trial.call(["feature1"])).to eq([0.42, model])

      expect(split_cache).to have_received(:dmatrix).with("train", ["feature1"])
      expect(split_cache).to have_received(:dmatrix).with("val", ["feature1"])
      expect(Ltr::Train::XgbTrainer).to have_received(:train_model)
        .with(dtrain, deval, { objective: "rank:ndcg" }, seed: 7, nthread: 4)
    end

    it "scores through the shared evaluation cache" do
      trial.call(["feature1"])

      expect(Ltr::Train::XgbEvaluator).to have_received(:evaluate_model)
        .with(model, df, ["feature1"], config, evaluation_cache: evaluation_cache)
    end

    it "raises when the metric it optimizes is not among the scores" do
      allow(Ltr::Train::XgbEvaluator).to receive(:evaluate_model).and_return({ "mrr" => 0.5 })

      expect { trial.call(["feature1"]) }.to raise_error(KeyError)
    end

    context "with a feature name that XGBoost rejects" do
      let(:df) do
        Rover::DataFrame.new("qid" => [1, 1], "brand_a[b" => [1, 0], "label" => [0, 1], "split" => %w[train train])
      end
      let(:split_cache) { Ltr::Data::SplitCache.new(df) }

      it "raises the same ArgumentError as training" do
        expect { trial.call(["brand_a[b"]) }
          .to raise_error(ArgumentError, /\[, \] or <.*brand_a\[b/)
      end
    end
  end
end
