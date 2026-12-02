# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Train::DeployMetric do
  let(:deploy_hash) { { "metric" => "ndcg", "minimum_metric_value" => 0.5 } }
  let(:config) { instance_double(Ltr::ConfigLoader, deploy: deploy_hash) }
  let(:metrics) { { "ndcg" => 0.9, "mrr" => 0.7 } }

  describe ".call" do
    it "returns the metric name, the threshold, the score and whether the score meets the threshold" do
      expect(described_class.call(config, metrics)).to eq({ metric_name: "ndcg", threshold: 0.5, score: 0.9, met: true })
    end

    it "reads the metric name case-insensitively" do
      deploy_hash["metric"] = "NDCG"

      expect(described_class.call(config, metrics)).to include(metric_name: "ndcg", score: 0.9)
    end

    it "reads metrics keyed by symbols" do
      expect(described_class.call(config, { ndcg: 0.9 })).to include(score: 0.9)
    end

    it "accepts a numeric string as the minimum" do
      deploy_hash["minimum_metric_value"] = "0.5"

      expect(described_class.call(config, metrics)).to include(threshold: 0.5)
    end

    it "returns a score equal to the minimum as is" do
      expect(described_class.call(config, { "ndcg" => 0.5 })).to include(score: 0.5, threshold: 0.5)
    end

    it "sets met to false below the minimum" do
      expect(described_class.call(config, { "ndcg" => 0.4 })).to include(met: false)
    end

    it "sets met to true at the minimum" do
      expect(described_class.call(config, { "ndcg" => 0.5 })).to include(met: true)
    end

    it "sets met to true above the minimum" do
      expect(described_class.call(config, { "ndcg" => 0.6 })).to include(met: true)
    end

    it "raises when the minimum is not numeric" do
      deploy_hash["minimum_metric_value"] = "abc"

      expect { described_class.call(config, metrics) }
        .to raise_error(StandardError, 'deploy.minimum_metric_value must be a numeric value (got "abc")')
    end

    it "raises when the metric is missing and lists the available metrics" do
      deploy_hash.delete("metric")

      expect { described_class.call(config, metrics) }
        .to raise_error(StandardError, "deploy.metric is required. Available metrics: mrr, ndcg")
    end

    it "reports the minimum first when both the minimum and the metric are bad" do
      deploy_hash.delete("metric")
      deploy_hash["minimum_metric_value"] = "abc"

      expect { described_class.call(config, metrics) }
        .to raise_error(StandardError, 'deploy.minimum_metric_value must be a numeric value (got "abc")')
    end

    it "raises when the metric is not in the evaluator output" do
      deploy_hash["metric"] = "map"

      expect { described_class.call(config, metrics) }
        .to raise_error(StandardError, "Deploy metric 'map' not found. Available: mrr, ndcg")
    end

    it "raises when the evaluator returned nil for the metric" do
      expect { described_class.call(config, { "ndcg" => nil }) }
        .to raise_error(StandardError, "Evaluator returned nil for metric 'ndcg'.")
    end
  end

  describe ".below_threshold_result" do
    it "returns the skipped deploy result with the metric, score and threshold" do
      deploy_metric = { metric_name: "ndcg", threshold: 0.5, score: 0.4, met: false }

      expect(described_class.below_threshold_result(deploy_metric)).to eq(
        { deployed: false, reason: :below_threshold, metric: "ndcg", score: 0.4, threshold: 0.5 }
      )
    end
  end
end
