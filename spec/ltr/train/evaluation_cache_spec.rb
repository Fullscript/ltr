# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Train::EvaluationCache do
  let(:df) do
    Rover::DataFrame.new(
      qid: [1, 1, 2, 2, 3, 3],
      feature1: [0.1, 0.2, 0.3, 0.4, 0.5, 0.6],
      label: [1, 0, 0, 1, 0, 0],
      split: %w[train train test test val val]
    )
  end

  let(:evaluation) { { "metrics" => ["mrr", "precision@1"], "min_relevance_grade" => 1 } }
  let(:config) do
    instance_double(Ltr::ConfigLoader, evaluation: evaluation)
  end

  let(:model) { instance_double(XGBoost::Booster, predict: [0.9, 0.1], best_iteration: nil, save_config: "{}") }

  before do
    allow(XGBoost::DMatrix).to receive(:new).and_return(instance_double(XGBoost::DMatrix))
  end

  describe ".for_metric" do
    it "scores only the metric it was built for" do
      allow(model).to receive(:predict).and_return([0.1, 0.9])

      cache = described_class.for_metric(df, config: config, metric: "precision@1", split: "test")

      expect(cache.evaluate(model, [:feature1])).to eq({ "precision@1" => 1.0 })
    end

    it "reads the sorted split from a shared split cache" do
      split_cache = Ltr::Data::SplitCache.new(df)
      allow(split_cache).to receive(:sorted).and_call_original

      described_class.for_metric(df, config: config, metric: "mrr", split: "test", split_cache: split_cache)

      expect(split_cache).to have_received(:sorted).with("test")
    end
  end

  describe "#initialize" do
    it "raises when there are no metrics to compute" do
      expect { described_class.new(df, split: "test") }
        .to raise_error(ArgumentError, "metrics_list is required")
    end

    it "raises when the split has no rows" do
      expect { described_class.new(df, split: "holdout", config: config) }
        .to raise_error(ArgumentError, "Split 'holdout' has no rows to evaluate")
    end
  end

  describe "#evaluate" do
    it "averages each metric over the queries of the split" do
      two_query_df = Rover::DataFrame.new(
        qid: [1, 1, 2, 2],
        feature1: [0.1, 0.2, 0.3, 0.4],
        label: [1, 0, 0, 1],
        split: %w[test test test test]
      )
      allow(model).to receive(:predict).and_return([0.9, 0.1, 0.9, 0.1])

      cache = described_class.new(two_query_df, split: "test", config: config)

      expect(cache.evaluate(model, [:feature1])).to eq({ "mrr" => 0.75, "precision@1" => 0.5 })
    end

    it "predicts with the trees up to the best round that early stopping found" do
      allow(model).to receive_messages(best_iteration: 4, save_config: { learner: { gradient_booster: { gbtree_model_param: { num_parallel_tree: "2" } } } }.to_json)
      allow(model).to receive(:predict).with(anything, ntree_limit: 10).and_return([0.1, 0.9])

      cache = described_class.new(df, split: "test", config: config)

      expect(cache.evaluate(model, [:feature1])).to eq({ "mrr" => 1.0, "precision@1" => 1.0 })
      expect(model).to have_received(:predict).with(anything, ntree_limit: 10).once
      expect(model).to have_received(:save_config).once
    end

    it "rejects infinite tj- before prediction, even when there is no best round" do
      allow(model).to receive(:save_config).and_return('{"learner":{"objective":{"ti+":[1.0],"tj-":[1.0,-Infinity]}}}')
      cache = described_class.new(df, split: "test", config: config)

      expect { cache.evaluate(model, [:feature1]) }.to raise_error(/XGBoost.*non-finite.*tj-/)
      expect(model).not_to have_received(:predict)
    end

    it "scores only the rows of its own split" do
      allow(model).to receive(:predict).and_return([0.1, 0.9])

      cache = described_class.new(df, split: "test", config: config)

      expect(cache.evaluate(model, [:feature1])).to eq({ "mrr" => 1.0, "precision@1" => 1.0 })
    end
  end

  describe "#evaluate gain function" do
    let(:graded_df) do
      Rover::DataFrame.new(
        qid: [1] * 6,
        feature1: [0.1, 0.9, 0.4, 0.3, 0.8, 0.2],
        label: [0, 1, 2, 3, 0, 1],
        split: %w[test] * 6
      )
    end

    before { allow(XGBoost::DMatrix).to receive(:new).and_call_original }

    def booster_trained_with(ndcg_exp_gain)
      train = XGBoost::DMatrix.new(graded_df[[:feature1]], label: graded_df[:label].to_a)
      train.group = [6]
      XGBoost.train({ objective: "rank:ndcg", ndcg_exp_gain: ndcg_exp_gain }, train, num_boost_round: 1)
    end

    def booster_trained_without_gain_key
      train = XGBoost::DMatrix.new(graded_df[[:feature1]], label: graded_df[:label].to_a)
      train.group = [6]
      XGBoost.train({ objective: "rank:ndcg" }, train, num_boost_round: 1)
    end

    def ndcg_for(booster)
      config = instance_double(Ltr::ConfigLoader, evaluation: { "metrics" => ["ndcg@5"], "min_relevance_grade" => 1 })
      described_class.new(graded_df, split: "test", config: config).evaluate(booster, [:feature1])
    end

    def metric_scores_ndcg(booster, exp_gain)
      preds = Ltr::Train::XgbTrainer.predict(booster, XGBoost::DMatrix.new(graded_df[[:feature1]]))
      per_query = Ltr::Data::Dataframe.group_by_qid(graded_df[:qid].to_a, preds, graded_df[:label].to_a).map do |pred, label|
        Ltr::Metrics::MetricScores.call(pred, label, ["ndcg@5"], min_relevance_grade: 1, ndcg_exp_gain: exp_gain)
      end
      { "ndcg@5" => (per_query.sum { |scores| scores["ndcg@5"] } / per_query.size).round(4) }
    end

    def expect_gain_used(booster, exp_gain)
      linear = metric_scores_ndcg(booster, false)
      exponential = metric_scores_ndcg(booster, true)

      expect(linear).not_to eq(exponential)
      expect(ndcg_for(booster)).to eq(exp_gain ? exponential : linear)
    end

    context "when the booster was trained with ndcg_exp_gain false, and the YAML leaves out the key because training read its settings from SSM" do
      it "scores with linear gain" do
        expect_gain_used(booster_trained_with(false), false)
      end
    end

    context "when the booster was trained with ndcg_exp_gain true" do
      it "scores with exponential gain" do
        expect_gain_used(booster_trained_with(true), true)
      end
    end

    context "when training left out ndcg_exp_gain" do
      it "scores with XGBoost's default, exponential gain" do
        expect_gain_used(booster_trained_without_gain_key, true)
      end
    end

    context "when the objective is not LambdaRank" do
      it "scores with exponential gain" do
        train = XGBoost::DMatrix.new(graded_df[[:feature1]], label: graded_df[:label].to_a)
        booster = XGBoost.train({ objective: "reg:squarederror" }, train, num_boost_round: 1)

        expect_gain_used(booster, true)
      end
    end

    context "with several fractional-label queries" do
      let(:labels) { [0.0, 0.5, 0.25, 0.75, 0.0, 0.5, 0.25, 1.0, 0.0] }
      let(:fractional_df) do
        Rover::DataFrame.new(
          qid: [1, 1, 1, 2, 2, 2, 3, 3, 3],
          feature1: [0.1, 0.9, 0.4, 0.3, 0.8, 0.2, 0.7, 0.5, 0.6],
          label: labels,
          split: %w[test] * 9
        )
      end

      def fractional_booster(ndcg_exp_gain)
        train = XGBoost::DMatrix.new(fractional_df[[:feature1]], label: fractional_df[:label].to_a)
        train.group = [3, 3, 3]
        XGBoost.train({ objective: "rank:ndcg", ndcg_exp_gain: ndcg_exp_gain }, train, num_boost_round: 1)
      end

      def fractional_cache
        config = instance_double(Ltr::ConfigLoader, evaluation: { "metrics" => ["ndcg@5"], "min_relevance_grade" => 0.5 })
        described_class.new(fractional_df, split: "test", config: config)
      end

      def expected_ndcg(booster, exp_gain)
        preds = Ltr::Train::XgbTrainer.predict(booster, XGBoost::DMatrix.new(fractional_df[[:feature1]]))
        scores = Ltr::Data::Dataframe.group_by_qid(fractional_df[:qid].to_a, preds, fractional_df[:label].to_a).map do |pred, label|
          Ltr::Metrics::Metrics.ndcg_score(pred, label, k: 5, exp_gain: exp_gain)
        end
        (scores.sum / scores.size).round(4)
      end

      context "when the booster saved linear gain" do
        it "scores every query with linear gain and reads the booster config once" do
          booster = fractional_booster(false)
          allow(booster).to receive(:save_config).and_call_original

          result = fractional_cache.evaluate(booster, [:feature1])

          expect(result).to eq({ "ndcg@5" => expected_ndcg(booster, false) })
          expect(booster).to have_received(:save_config).once
        end
      end

      context "when one cache scores two boosters with different saved gains" do
        let(:labels) { [0, 1, 2, 3, 0, 1, 2, 0, 1] }

        it "scores each booster with its own saved gain" do
          cache = fractional_cache
          linear = fractional_booster(false)
          exponential = fractional_booster(true)

          expect(cache.evaluate(linear, [:feature1])).to eq({ "ndcg@5" => expected_ndcg(linear, false) })
          expect(cache.evaluate(exponential, [:feature1])).to eq({ "ndcg@5" => expected_ndcg(exponential, true) })
        end
      end
    end
  end

  describe "#evaluate_metric" do
    it "returns the score of the one named metric" do
      allow(model).to receive(:predict).and_return([0.1, 0.9])

      cache = described_class.new(df, split: "test", config: config)

      expect(cache.evaluate_metric(model, [:feature1], "mrr")).to eq(1.0)
    end
  end

  describe "metric name case" do
    it "returns an upper case metric name as the lowercase score" do
      allow(model).to receive(:predict).and_return([0.1, 0.9])
      cache = described_class.new(df, split: "test", config: config)

      expect(cache.evaluate_metric(model, [:feature1], "MRR")).to eq(1.0)
    end

    it "keys the results in lowercase when the config lists upper case names" do
      allow(model).to receive(:predict).and_return([0.1, 0.9])
      cache = described_class.new(df, split: "test", config: instance_double(Ltr::ConfigLoader, evaluation: { "metrics" => ["MRR", "Precision@1"], "min_relevance_grade" => 1 }))

      expect(cache.evaluate(model, [:feature1]).keys).to eq(["mrr", "precision@1"])
    end
  end

  describe "min relevance" do
    let(:evaluation) { { "metrics" => ["precision@3"], "min_relevance_percentile" => 60 } }

    it "resolves min_relevance_percentile to a label threshold from the split's labels" do
      graded_df = Rover::DataFrame.new(
        qid: [1, 1, 1, 1, 1],
        feature1: [0.1, 0.2, 0.3, 0.4, 0.5],
        label: [0, 1, 2, 3, 4],
        split: %w[test test test test test]
      )
      allow(model).to receive(:predict).and_return([0.1, 0.2, 0.3, 0.4, 0.5])

      cache = described_class.new(graded_df, split: "test", config: config)

      expect(cache.evaluate(model, [:feature1])).to eq({ "precision@3" => 0.6667 })
    end

    it "raises when neither a grade nor a percentile is configured" do
      no_threshold = instance_double(
        Ltr::ConfigLoader, evaluation: { "metrics" => ["mrr"] }
      )

      expect { described_class.new(df, split: "test", config: no_threshold) }
        .to raise_error(ArgumentError, "min_relevance_grade or min_relevance_percentile is required")
    end
  end
end
