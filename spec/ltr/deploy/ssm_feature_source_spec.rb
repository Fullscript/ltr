# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Deploy::SsmFeatureSource do
  let(:config) { instance_double(Ltr::ConfigLoader) }
  let(:source) { described_class.new(config, log_prefix: "SagemakerDeployer") }

  describe "#load" do
    it "asks the loader for the key and returns its features" do
      allow(Ltr::Ssm::Loader).to receive(:call).with(config, load_all_features: true).and_return({ all_features: %w[a b] })

      expect(source.load(:all_features)).to eq(%w[a b])
    end

    it "raises naming the key when the loader returns none" do
      allow(Ltr::Ssm::Loader).to receive(:call).and_return({ all_features: [] })

      expect { source.load(:all_features) }.to raise_error("No all_features found in SSM data")
    end

    it "raises naming the key when the loader returns nil" do
      allow(Ltr::Ssm::Loader).to receive(:call).and_return({ feature_store_features: nil })

      expect { source.load(:feature_store_features) }.to raise_error("No feature_store_features found in SSM data")
    end

    [{}, "", false].each do |invalid|
      it "raises when feature_store_features is #{invalid.inspect}" do
        allow(Ltr::Ssm::Loader).to receive(:call).and_return({ feature_store_features: invalid })

        expect { source.load(:feature_store_features) }.to raise_error("No feature_store_features found in SSM data")
      end
    end

    it "returns an empty feature store list" do
      allow(Ltr::Ssm::Loader).to receive(:call).and_return({ feature_store_features: [] })

      expect(source.load(:feature_store_features)).to eq([])
    end
  end
end
