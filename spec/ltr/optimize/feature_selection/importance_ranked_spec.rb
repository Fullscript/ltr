# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Optimize::FeatureSelection::ImportanceRanked do
  subject(:strategy) do
    described_class.new(trial: trial, min_features: min_features, complexity_penalty: complexity_penalty)
  end

  let(:min_features) { 2 }
  let(:complexity_penalty) { 0.0 }
  let(:default_score) { 0.5 }
  let(:raw_scores) { {} }
  let(:importance) { { "b" => 10.0, "d" => 5.0, "a" => 1.0 } }
  let(:model) { instance_double(XGBoost::Booster, score: importance) }

  let(:trial) do
    instance_double(Ltr::Optimize::FeatureSelection::Trial).tap do |double|
      allow(double).to receive(:call) { |features| [raw_scores.fetch(features.sort, default_score), model] }
    end
  end

  before { allow(Ltr.config.logger).to receive(:info) }

  describe "#call" do
    let(:raw_scores) do
      {
        %w[a b c d] => 0.80,
        %w[a b d] => 0.90,
        %w[b d] => 0.85,
      }
    end

    it "ranks by total_gain and keeps the best-scoring prefix" do
      expect(strategy.call(%w[a b c d])).to eq(%w[a b d])

      expect(model).to have_received(:score).with(importance_type: "total_gain")
      expect(trial).to have_received(:call).with(%w[a b c d])
      expect(trial).to have_received(:call).with(%w[a b d])
      expect(trial).to have_received(:call).with(%w[b d])
    end

    it "trains once per cut plus once for the ranking" do
      strategy.call(%w[a b c d])

      expect(trial).to have_received(:call).exactly(3).times
    end

    context "when the booster keys importance positionally" do
      let(:importance) { { "f1" => 10.0, "f3" => 5.0, "f0" => 1.0 } }

      it "remaps f<index> keys against the feature list" do
        expect(strategy.call(%w[a b c d])).to eq(%w[a b d])
      end
    end

    context "when scores tie across cuts" do
      let(:raw_scores) { {} }

      it "prefers the smaller feature set" do
        expect(strategy.call(%w[a b c d])).to eq(%w[b d])
      end
    end

    context "when the full set scores best" do
      let(:raw_scores) { { %w[a b c d] => 0.99 } }

      it "keeps every feature" do
        expect(strategy.call(%w[a b c d])).to eq(%w[a b c d])
      end
    end

    context "when a feature was never split on" do
      let(:importance) { { "a" => 1.0 } }
      let(:raw_scores) { { %w[a b] => 0.95 } }

      it "ranks it last, behind every feature the booster used" do
        expect(strategy.call(%w[a b c d])).to eq(%w[a b])
      end
    end
  end
end
