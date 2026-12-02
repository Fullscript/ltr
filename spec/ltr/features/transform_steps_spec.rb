# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Features::TransformSteps do
  fixture = JSON.parse(File.read(File.expand_path("../../fixtures/feature_transforms.json", __dir__)))

  fixture["cases"].each do |example_case|
    it "matches the shared fixture for #{example_case["name"]}" do
      actual = described_class.apply(fixture["steps"], example_case["feature"], example_case["value"])

      expect(actual).to be_within(1e-9).of(example_case["expected"])
    end
  end

  it "leaves a value that is not a number as it is" do
    expect(described_class.apply(fixture["steps"], "bm25_title", nil)).to be_nil
    expect(described_class.apply(fixture["steps"], "bm25_title", "text")).to eq("text")
  end

  it "keeps NaN as NaN" do
    expect(described_class.apply(fixture["steps"], "view_count", Float::NAN)).to be_nan
  end
end
