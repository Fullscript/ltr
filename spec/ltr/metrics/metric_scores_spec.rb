# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Metrics::MetricScores do
  let(:preds) { [0.1, 0.2, 0.3, 4, 70] }
  let(:labels) { [10, 0, 0, 1, 5] }
  let(:metrics) {
    [
      "ndcg", "ndcg@2",
      "map", "map@2",
      "mrr", "mrr@2",
      "precision", "precision@2",
      "recall", "recall@2"
    ]
  }

  describe "metric name case" do
    it "scores NDCG@2 and ndcg@2 the same and reports one lowercase key" do
      upper = described_class.call(preds, labels, ["NDCG@2"])
      mixed = described_class.call(preds, labels, ["Ndcg@2"])
      lower = described_class.call(preds, labels, ["ndcg@2"])

      expect(upper).to eq(lower)
      expect(mixed).to eq(lower)
      expect(lower.keys).to eq(["ndcg@2"])
    end

    it "reports one key when a name is listed in two cases" do
      expect(described_class.call(preds, labels, ["NDCG@2", "ndcg@2"]).keys).to eq(["ndcg@2"])
    end
  end

  describe "#call" do
    it "calculates all metrics correctly" do
      result = described_class.call(
        preds,
        labels,
        metrics
      )

      expect(result.keys).to contain_exactly(
        "ndcg", "ndcg@2",
        "map", "map@2",
        "mrr", "mrr@2",
        "precision", "precision@2",
        "recall", "recall@2"
      )
      expect(result.values).to all(be_a(Float))
    end

    it "returns 0.0 for metrics if no relevant labels" do
      result = described_class.call(
        preds,
        [0, 0, 0, 0, 0],
        metrics
      )

      expect(result.values).to all(eq(0.0))
    end

    it "uses linear NDCG gain by default" do
      result = described_class.call(preds, labels, metrics)

      expect(result["ndcg"]).to be_within(0.0001).of(0.6957)
      expect(result["ndcg@2"]).to be_within(0.0001).of(0.4281)
    end

    it "uses the exponential NDCG gain when ndcg_exp_gain is set" do
      result = described_class.call(preds, labels, metrics, ndcg_exp_gain: true)

      expect(result["ndcg"]).to be_within(0.0001).of(0.4097)
      expect(result["ndcg@2"]).to be_within(0.0001).of(0.0303)
    end

    it "leaves the threshold metrics untouched by ndcg_exp_gain" do
      linear = described_class.call(preds, labels, metrics)
      exponential = described_class.call(preds, labels, metrics, ndcg_exp_gain: true)

      threshold_metrics = metrics.grep_v(/\Andcg/)

      expect(exponential.slice(*threshold_metrics)).to eq(linear.slice(*threshold_metrics))
    end

    it "applies min_relevance_grade to the threshold metrics" do
      strict = described_class.call(preds, labels, ["recall@2", "map"], min_relevance_grade: 5)
      default = described_class.call(preds, labels, ["recall@2", "map"])

      expect(strict["recall@2"]).to be_within(0.0001).of(0.5)
      expect(strict["map"]).to be_within(0.0001).of(0.7)
      expect(default["recall@2"]).to be_within(0.0001).of(0.6667)
      expect(default["map"]).to be_within(0.0001).of(0.8667)
    end

    it "makes the MRR skip an item below min_relevance_grade" do
      scores = described_class.call([0.9, 0.5], [1, 2], ["mrr"], min_relevance_grade: 2)

      expect(scores["mrr"]).to eq(0.5)
    end

    it "scores over every item when a metric has no @k cutoff" do
      result = described_class.call(preds, labels, ["precision", "precision@2"])

      expect(result).to eq({ "precision" => 0.6, "precision@2" => 1.0 })
    end

    it "reads metric names case-insensitively and reports them in lowercase" do
      result = described_class.call(preds, labels, ["NDCG@2"])

      expect(result["ndcg@2"]).to be_within(0.0001).of(0.4281)
    end

    it "sorts the predictions once for the whole metric set" do
      allow(Ltr::Metrics::Metrics).to receive(:descending_indices).and_call_original

      described_class.call(preds, labels, metrics)

      expect(Ltr::Metrics::Metrics).to have_received(:descending_indices).once
    end

    it "raises on a metric it does not implement" do
      expect { described_class.call(preds, labels, ["auc@5"]) }
        .to raise_error(ArgumentError, /auc@5/)
    end
  end

  describe ".validate_spec!" do
    it "accepts exactly the metrics that have a scorer in Ltr::Metrics::Metrics" do
      scorer_names = (Ltr::Metrics::Metrics.singleton_methods - [:dcg_score]).filter_map { |name| name[/\A(.+)_score\z/, 1] }

      expect(described_class::SCORERS.keys).to match_array(scorer_names)
    end

    it "accepts every scorer name, with and without a cutoff" do
      described_class::SCORERS.each_key do |name|
        expect { described_class.validate_spec!(name, "metric") }.not_to raise_error
        expect { described_class.validate_spec!("#{name}@12", "metric") }.not_to raise_error
        expect { described_class.call(preds, labels, [name, "#{name}@2"]) }.not_to raise_error
      end
    end

    ["ndgc@12", "ndcg@0", "ndcg@", "ndcg@1.5", "", nil, 12].each do |spec|
      it "raises ConfigurationError for #{spec.inspect}" do
        expect { described_class.validate_spec!(spec, "optimization.metric_to_optimize") }
          .to raise_error(Ltr::ConfigurationError, /optimization\.metric_to_optimize must be one of ndcg, map, mrr, precision, recall, optionally followed by @ and a cutoff of at least 1 \(got #{Regexp.escape(spec.inspect)}\)/)
      end
    end
  end
end
