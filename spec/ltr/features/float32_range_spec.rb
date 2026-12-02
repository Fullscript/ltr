# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Features::Float32Range do
  let(:max) { described_class::FLOAT32_MAX }

  it "has the same FLOAT32_MAX as inference.py, which tests/python/test_feature_transforms.py checks against the same fixture value" do
    fixture = JSON.parse(File.read(File.expand_path("../../fixtures/serving_rows.json", __dir__)))

    expect(max).to eq(fixture["float32_max"])
  end

  describe ".clamp" do
    it "limits infinities and numbers past the float32 range to the limit with the same sign" do
      expect(described_class.clamp(Float::INFINITY)).to eq(max)
      expect(described_class.clamp(-Float::INFINITY)).to eq(-max)
      expect(described_class.clamp(1e39)).to eq(max)
      expect(described_class.clamp(-1e39)).to eq(-max)
    end

    it "returns a number inside the range as a float" do
      expect(described_class.clamp(3)).to eq(3.0)
      expect(described_class.clamp(-3.0e38)).to eq(-3.0e38)
    end

    it "returns nil and NaN as they are" do
      expect(described_class.clamp(nil)).to be_nil
      expect(described_class.clamp(Float::NAN)).to be_nan
    end
  end
end
