# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Optimize::FeatureSelection::Strategy do
  let(:trial) { instance_double(Ltr::Optimize::FeatureSelection::Trial) }
  let(:options) { { trial: trial, min_features: 2, complexity_penalty: 0.0 } }

  describe ".build" do
    it "defaults to greedy backward elimination when no strategy is configured" do
      expect(described_class.build(nil, **options)).to be_a(Ltr::Optimize::FeatureSelection::GreedyBackward)
    end

    it "builds each known strategy by name" do
      expect(described_class.build("greedy_backward", **options))
        .to be_a(Ltr::Optimize::FeatureSelection::GreedyBackward)
      expect(described_class.build("importance_ranked", **options))
        .to be_a(Ltr::Optimize::FeatureSelection::ImportanceRanked)
      expect(described_class.build("rfe", **options)).to be_a(Ltr::Optimize::FeatureSelection::Rfe)
    end

    it "accepts a symbol" do
      expect(described_class.build(:importance_ranked, **options))
        .to be_a(Ltr::Optimize::FeatureSelection::ImportanceRanked)
    end

    it "raises for an unknown strategy, naming the known ones" do
      expect {
        described_class.build("random_forest", **options)
      }.to raise_error(Ltr::ConfigurationError, /optimization\.feature_selection\.strategy must be one of greedy_backward, importance_ranked, rfe \(got "random_forest"\)/)
    end
  end

  describe ".known?" do
    it "recognizes the configured names" do
      expect(described_class.known?("greedy_backward")).to be(true)
      expect(described_class.known?("rfe")).to be(true)
      expect(described_class.known?(:importance_ranked)).to be(true)
      expect(described_class.known?("nope")).to be(false)
    end
  end

  describe "#call" do
    it "is not implemented on the base class" do
      expect { described_class.new(**options).call(%w[a b]) }.to raise_error(NotImplementedError)
    end
  end
end
