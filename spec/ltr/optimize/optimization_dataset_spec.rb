# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Optimize::OptimizationDataset do
  let(:df) do
    Rover::DataFrame.new(
      qid: [1, 1, 2, 2, 3, 3],
      feature1: [0.1, 0.2, 0.3, 0.4, 0.5, 0.6],
      label: [0, 1, 1, 0, 0, 1],
      split: %w[train train val val test test]
    )
  end

  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      early_stopping_split: Ltr::Data::Splits::VAL,
      optimization_split: Ltr::Data::Splits::VAL
    )
  end

  it "holds one split cache for the whole run" do
    dataset = described_class.new(df, config)

    expect(dataset.split_cache).to be_a(Ltr::Data::SplitCache)
    expect(dataset.split_cache).to equal(dataset.split_cache)
  end

  it "resolves the configured split roles" do
    dataset = described_class.new(df, config)

    expect(dataset.early_stopping_split).to eq("val")
    expect(dataset.optimization_split).to eq("val")
  end

  it "resolves each role once, however many optimizers read it" do
    allow(Ltr::Data::Splits).to receive(:resolve).and_call_original

    described_class.new(df, config)

    expect(Ltr::Data::Splits).to have_received(:resolve).twice
  end

  it "falls back for a dataset built before val existed" do
    two_way = Rover::DataFrame.new(
      qid: [1, 1, 2, 2],
      feature1: [0.1, 0.2, 0.3, 0.4],
      label: [0, 1, 1, 0],
      split: %w[train train test test]
    )
    allow(Ltr.config.logger).to receive(:warn)

    dataset = described_class.new(two_way, config)

    expect(dataset.early_stopping_split).to eq("test")
    expect(dataset.optimization_split).to eq("test")
  end

  it "raises unless it is given a dataframe" do
    expect { described_class.new("not_a_dataframe", config) }
      .to raise_error(ArgumentError, "df must be a dataframe")
  end
end
