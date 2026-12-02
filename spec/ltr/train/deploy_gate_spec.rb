# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Train::DeployGate do
  let(:deploy) { { "enabled" => true, "metric" => "NDCG@5", "minimum_metric_value" => 0.5 } }
  let(:config) { instance_double(Ltr::ConfigLoader, deploy: deploy) }

  it "finds the metric whatever the case of deploy.metric" do
    gate = described_class.new(config, nil, { "ndcg@5" => 0.4 })

    expect(gate.call).to include(reason: :below_threshold, metric: "ndcg@5", score: 0.4)
  end
end
