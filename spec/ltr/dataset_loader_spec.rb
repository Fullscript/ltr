# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Data::DatasetLoader do
  let(:config) do
    instance_double(Ltr::ConfigLoader, modelling_dataset_path: "tmp/dataset.csv")
  end

  let(:valid_df) do
    Rover::DataFrame.new(
      qid: [1, 1, 2, 2],
      feature1: [0.1, 0.2, 0.3, 0.4],
      label: [0, 1, 0, 1],
      split: %w[train train test test]
    )
  end

  describe ".load" do
    it "reads, standardizes NaNs, and validates required columns" do
      allow(Ltr::Data::Csv).to receive(:read).with(config).and_return(valid_df)
      allow(Ltr::Data::Csv).to receive(:standardize_nans).with(valid_df).and_return(valid_df)

      result = described_class.load(config)

      expect(result).to eq(valid_df)
    end

    it "raises InvalidDatasetError when required columns are missing" do
      invalid_df = valid_df.except(:qid)
      allow(Ltr::Data::Csv).to receive(:read).with(config).and_return(invalid_df)
      allow(Ltr::Data::Csv).to receive(:standardize_nans).with(invalid_df).and_return(invalid_df)

      expect {
        described_class.load(config)
      }.to raise_error(Ltr::InvalidDatasetError, /Missing required columns: qid/)
    end
  end
end
