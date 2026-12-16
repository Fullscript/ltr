# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Optimize::FeatureSelection::Rfe do
  subject(:strategy) do
    described_class.new(trial: trial, min_features: min_features, complexity_penalty: complexity_penalty)
  end

  let(:min_features) { 2 }
  let(:complexity_penalty) { 0.0 }
  let(:default_score) { 0.5 }
  let(:raw_scores) { {} }
  let(:rejected_sets) { [] }
  let(:rejected_sets) { [] }

  let(:importances) do
    {
      %w[a b c d] => { "b" => 10.0, "d" => 5.0, "a" => 1.0, "c" => 0.5 },
      %w[a b d] => { "b" => 10.0, "a" => 5.0, "d" => 0.5 },
      %w[a b] => { "b" => 10.0, "a" => 1.0 },
    }
  end

  let(:trial) do
    instance_double(Ltr::Optimize::FeatureSelection::Trial).tap do |double|
      allow(double).to receive(:call) do |features|
        key = features.sort
        raise Ltr::Train::XgbTrainer::InvalidPositionBiasError, "non-finite tj-" if rejected_sets.include?(key)

        [raw_scores.fetch(key, default_score), instance_double(XGBoost::Booster, score: importances.fetch(key, {}))]
      end
    end
  end

  before { allow(Ltr.config.logger).to receive(:info) }

  describe "#call" do
    let(:raw_scores) do
      {
        %w[a b c d] => 0.80,
        %w[a b d] => 0.90,
        %w[a b] => 0.85,
      }
    end

    it "drops the least important feature and keeps the best-scoring set" do
      expect(strategy.call(%w[a b c d])).to eq(%w[a b d])
    end

    it "re-ranks after each drop, so it can drop a feature the first ranking rated highly" do
      strategy.call(%w[a b c d])

      expect(trial).to have_received(:call).with(%w[a b c d])
      expect(trial).to have_received(:call).with(%w[a b d])
      expect(trial).to have_received(:call).with(%w[a b])
    end

    it "trains once per elimination plus once for the full set" do
      strategy.call(%w[a b c d])

      expect(trial).to have_received(:call).exactly(3).times
    end

    it "never trains on fewer than min_features" do
      strategy.call(%w[a b c d])

      expect(trial).not_to have_received(:call).with(satisfy { |set| set.size < min_features })
    end

    it "asks for total_gain importance" do
      model = instance_double(XGBoost::Booster, score: { "b" => 2.0, "a" => 1.0 })
      allow(trial).to receive(:call).and_return([0.5, model])

      strategy.call(%w[a b c])

      expect(model).to have_received(:score).with(importance_type: "total_gain")
    end

    context "when a smaller set has non-finite position bias" do
      before do
        allow(Ltr.config.logger).to receive(:warn)
        rejected_sets << %w[a b d]
      end

      it "stops the sweep and keeps the best valid set" do
        expect(strategy.call(%w[a b c d])).to eq(%w[a b c d])
        expect(Ltr.config.logger).to have_received(:warn).with(/Rejected feature set.*non-finite tj-/)
      end
    end

    it "fails clearly when the trial on all features has non-finite position bias" do
      allow(trial).to receive(:call).and_raise(Ltr::Train::XgbTrainer::InvalidPositionBiasError, "non-finite tj-")

      expect { strategy.call(%w[a b c d]) }.to raise_error(Ltr::Error, /No valid feature selection trial/)
    end

    it "returns the selected features in the caller's order" do
      expect(strategy.call(%w[d c b a])).to eq(%w[d b a])
    end

    context "when scores tie across sizes" do
      let(:raw_scores) { {} }

      it "prefers the smaller feature set" do
        expect(strategy.call(%w[a b c d])).to eq(%w[a b])
      end
    end

    context "when the full set scores best" do
      let(:raw_scores) { { %w[a b c d] => 0.99 } }

      it "keeps every feature" do
        expect(strategy.call(%w[a b c d])).to eq(%w[a b c d])
      end
    end

    context "when the complexity penalty outweighs the raw score" do
      let(:complexity_penalty) { 0.05 }
      let(:raw_scores) do
        {
          %w[a b c d] => 0.90,
          %w[a b d] => 0.88,
          %w[a b] => 0.85,
        }
      end

      it "prefers the smaller set even though the full set has the best raw score" do
        expect(strategy.call(%w[a b c d])).to eq(%w[a b])
      end
    end

    context "when already at min_features" do
      it "scores the set once and returns it unchanged" do
        expect(strategy.call(%w[a b])).to eq(%w[a b])
        expect(trial).to have_received(:call).exactly(1).time
      end
    end

    context "when a feature was never split on" do
      let(:importances) { { %w[a b c d] => { "a" => 1.0 } } }
      let(:raw_scores) { { %w[a b c] => 0.95 } }

      it "drops it first, behind every feature the booster used" do
        strategy.call(%w[a b c d])

        expect(trial).to have_received(:call).with(%w[a b c])
      end
    end
  end
end
