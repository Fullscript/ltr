# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Optimize::FeatureSelection::GreedyBackward do
  subject(:strategy) do
    described_class.new(trial: trial, min_features: min_features, complexity_penalty: complexity_penalty)
  end

  let(:min_features) { 1 }
  let(:complexity_penalty) { 0.0 }
  let(:default_score) { 0.5 }
  let(:raw_scores) { {} }
  let(:rejected_sets) { [] }
  let(:model) { instance_double(XGBoost::Booster) }

  let(:trial) do
    instance_double(Ltr::Optimize::FeatureSelection::Trial).tap do |double|
      allow(double).to receive(:call) do |features|
        raise Ltr::Train::XgbTrainer::InvalidPositionBiasError, "non-finite ti+" if rejected_sets.include?(features.sort)

        [raw_scores.fetch(features.sort, default_score), model]
      end
    end
  end

  before { allow(Ltr.config.logger).to receive(:info) }

  describe "#call" do
    context "when removing a feature improves the score" do
      let(:raw_scores) do
        {
          %w[a b c] => 0.80,
          %w[b c] => 0.90,
          %w[a c] => 0.70,
          %w[a b] => 0.85,
          ["b"] => 0.85,
          ["c"] => 0.80,
        }
      end

      it "drops the best single removal and stops once nothing improves" do
        expect(strategy.call(%w[a b c])).to eq(%w[b c])
        expect(Ltr.config.logger).to have_received(:info).with(/Removed feature: a/)
        expect(Ltr.config.logger).to have_received(:info).with("No further improvements found. Stopping feature removal.")
      end
    end

    context "when no removal improves the score" do
      let(:raw_scores) { { %w[a b c] => 0.90 } }

      it "keeps every feature" do
        expect(strategy.call(%w[a b c])).to eq(%w[a b c])
        expect(trial).to have_received(:call).exactly(4).times
      end

      it "reports the raw score of the set it kept" do
        strategy.call(%w[a b c])

        expect(Ltr.config.logger).to have_received(:info).with("Feature count: 3, Penalized score: 0.9, Raw score: 0.9")
      end
    end

    context "when the complexity penalty makes every removal an improvement" do
      let(:complexity_penalty) { 0.1 }
      let(:min_features) { 2 }

      it "stops at min_features" do
        expect(strategy.call(%w[a b c d]).size).to eq(2)
      end
    end

    context "when a removal trial has non-finite position bias" do
      let(:raw_scores) do
        { %w[a b c] => 0.80, %w[b c] => 0.90, %w[a c] => 0.70, %w[a b] => 0.85, ["c"] => 0.80 }
      end

      before do
        allow(Ltr.config.logger).to receive(:warn)
        rejected_sets << %w[b c]
      end

      it "skips the rejected removal and keeps the best valid one" do
        expect(strategy.call(%w[a b c])).to eq(%w[a b])
        expect(Ltr.config.logger).to have_received(:warn).with(/Rejected feature set \["b", "c"\].*non-finite ti\+/)
      end
    end

    context "when the trial on all features has non-finite position bias" do
      before do
        allow(trial).to receive(:call).and_raise(Ltr::Train::XgbTrainer::InvalidPositionBiasError, "non-finite ti+")
      end

      it "fails clearly" do
        expect { strategy.call(%w[a b c]) }.to raise_error(Ltr::Error, /No valid feature selection trial/)
      end
    end

    it "leaves the caller's feature list untouched" do
      features = %w[a b c]
      strategy.call(features)

      expect(features).to eq(%w[a b c])
    end
  end
end
