# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Train::Utils do
  describe ".filter_features" do
    let(:df) do
      Rover::DataFrame.new(
        qid: [1, 1, 2, 2],
        feature1: [0.1, 0.2, 0.3, 0.4],
        feature2: [1.1, 1.2, 1.3, 1.4],
        label: [0, 1, 0, 1],
        split: %w[train train test test]
      )
    end
    let(:mode) { "training" }

    context "when all features are available" do
      let(:features) { %i[feature1 feature2] }

      it "returns all features without logging warnings" do
        allow(Ltr.config.logger).to receive(:info)
        allow(Ltr.config.logger).to receive(:warn)

        result = described_class.filter_features(df, features, mode)

        expect(result).to eq(%i[feature1 feature2])
        expect(Ltr.config.logger).to have_received(:info).with("Filtering features for #{mode}. Requested features: 2")
        expect(Ltr.config.logger).to have_received(:info).with("Feature filtering completed for #{mode}. Available features: 2")
        expect(Ltr.config.logger).not_to have_received(:warn)
      end
    end

    context "when some features are missing" do
      let(:features) { %i[feature1 feature2 missing_feature] }

      it "warns and returns only available features" do
        allow(Ltr.config.logger).to receive(:info)
        allow(Ltr.config.logger).to receive(:warn)

        result = described_class.filter_features(df, features, mode)

        expect(result).to eq(%i[feature1 feature2])
        expect(Ltr.config.logger).to have_received(:info).with("Filtering features for #{mode}. Requested features: 3")
        expect(Ltr.config.logger).to have_received(:warn).with(
          "Missing features in dataset: missing_feature. These features will be excluded for #{mode}."
        )
        expect(Ltr.config.logger).to have_received(:info).with("Feature filtering completed for #{mode}. Available features: 2")
      end
    end

    context "when multiple features are missing" do
      let(:features) { %i[feature1 missing1 missing2] }

      it "warns with every missing feature name" do
        allow(Ltr.config.logger).to receive(:info)
        allow(Ltr.config.logger).to receive(:warn)

        result = described_class.filter_features(df, features, mode)

        expect(result).to eq(%i[feature1])
        expect(Ltr.config.logger).to have_received(:info).with("Filtering features for #{mode}. Requested features: 3")
        expect(Ltr.config.logger).to have_received(:warn).with(
          "Missing features in dataset: missing1, missing2. These features will be excluded for #{mode}."
        )
        expect(Ltr.config.logger).to have_received(:info).with("Feature filtering completed for #{mode}. Available features: 1")
      end
    end

    context "when features list is empty" do
      let(:features) { [] }

      it "raises ArgumentError" do
        expect {
          described_class.filter_features(df, features, mode)
        }.to raise_error(ArgumentError, "No valid features found in dataset. Missing features:  for #{mode}")
      end
    end

    context "when no features are available" do
      let(:features) { %i[missing1 missing2] }

      it "raises ArgumentError" do
        allow(Ltr.config.logger).to receive(:info)
        allow(Ltr.config.logger).to receive(:warn)

        expect {
          described_class.filter_features(df, features, mode)
        }.to raise_error(ArgumentError, "No valid features found in dataset. Missing features: missing1, missing2 for #{mode}")

        expect(Ltr.config.logger).to have_received(:info).with("Filtering features for #{mode}. Requested features: 2")
        expect(Ltr.config.logger).to have_received(:warn).with(
          "Missing features in dataset: missing1, missing2. These features will be excluded for #{mode}."
        )
      end
    end
  end
end
