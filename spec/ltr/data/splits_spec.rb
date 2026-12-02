# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Data::Splits do
  def dataframe(splits)
    Rover::DataFrame.new(split: splits)
  end

  describe ".names_in" do
    it "returns the split names the dataframe carries" do
      expect(described_class.names_in(dataframe(%w[train train val test])).sort).to eq(%w[test train val])
    end
  end

  describe "role resolvers" do
    let(:logger) { instance_double(Logger, warn: nil) }
    let(:config) do
      instance_double(
        Ltr::ConfigLoader,
        early_stopping_split: "val",
        optimization_split: "test",
        evaluation_split: "train"
      )
    end

    before { allow(Ltr.config).to receive(:logger).and_return(logger) }

    it "returns the configured split for each role when the dataset has it" do
      df = dataframe(%w[train val test])

      expect(described_class.early_stopping_in(df, config)).to eq("val")
      expect(described_class.optimization_in(df, config)).to eq("test")
      expect(described_class.evaluation_in(df, config)).to eq("train")
    end

    it "names the asking role in the fallback warning" do
      df = dataframe(%w[train test])
      missing_val_config = instance_double(
        Ltr::ConfigLoader,
        early_stopping_split: "val",
        optimization_split: "val",
        evaluation_split: "val"
      )

      described_class.early_stopping_in(df, missing_val_config)
      described_class.optimization_in(df, missing_val_config)
      described_class.evaluation_in(df, missing_val_config)

      expect(logger).to have_received(:warn).with(/so early stopping falls back/)
      expect(logger).to have_received(:warn).with(/so the optimization objective falls back/)
      expect(logger).to have_received(:warn).with(/so evaluation falls back/)
    end
  end

  describe ".resolve" do
    let(:logger) { instance_double(Logger, warn: nil) }

    before { allow(Ltr.config).to receive(:logger).and_return(logger) }

    it "returns the configured split when the dataset has it" do
      split = described_class.resolve(dataframe(%w[train val test]), "val", role: "early stopping")

      expect(split).to eq("val")
      expect(logger).not_to have_received(:warn)
    end

    it "falls back to test and warns when the configured split is absent" do
      split = described_class.resolve(dataframe(%w[train test]), "val", role: "early stopping")

      expect(split).to eq("test")
      expect(logger).to have_received(:warn).with(/no 'val' rows, so early stopping falls back to the 'test' split/)
    end

    it "raises when neither the configured split nor test is present" do
      expect {
        described_class.resolve(dataframe(%w[train]), "val", role: "evaluation")
      }.to raise_error(
        Ltr::InvalidDatasetError,
        "Dataset has no 'val' rows for evaluation and no 'test' rows to fall back to (splits present: train)"
      )
    end
  end

  describe ".validate_ratios!" do
    it "accepts ratios naming every split and summing to 1" do
      expect {
        described_class.validate_ratios!({ "train" => 0.7, "val" => 0.15, "test" => 0.15 })
      }.not_to raise_error
    end

    it "accepts symbol keys" do
      expect {
        described_class.validate_ratios!({ train: 0.7, val: 0.15, test: 0.15 })
      }.not_to raise_error
    end

    it "raises unless given a hash" do
      expect { described_class.validate_ratios!(0.7) }.to raise_error(ArgumentError, "must be a hash")
    end

    it "raises when a split is missing" do
      expect {
        described_class.validate_ratios!({ "train" => 0.8, "test" => 0.2 })
      }.to raise_error(ArgumentError, "must name exactly train, val, test (got test, train)")
    end

    it "raises when a ratio is not numeric or out of range" do
      expect {
        described_class.validate_ratios!({ "train" => 0.7, "val" => 0.15, "test" => "0.15" })
      }.to raise_error(ArgumentError, /must each be numeric and between 0 and 1/)
    end

    it "raises when the ratios do not sum to 1" do
      expect {
        described_class.validate_ratios!({ "train" => 0.7, "val" => 0.15, "test" => 0.1 })
      }.to raise_error(ArgumentError, "must sum to 1 (got 0.95)")
    end

    it "raises when train would be empty" do
      expect {
        described_class.validate_ratios!({ "train" => 0, "val" => 0.5, "test" => 0.5 })
      }.to raise_error(ArgumentError, "must give train a ratio greater than 0")
    end
  end
end
