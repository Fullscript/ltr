# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::NegativeRank do
  it "pins the rank of one seed, group key and doc id" do
    expect(described_class.for(1967, ["red shoes"], "prodA")).to eq(8055891088893274450)
  end
end
