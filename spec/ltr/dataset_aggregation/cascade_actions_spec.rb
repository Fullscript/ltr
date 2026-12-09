# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::CascadeActions do
  describe ".for" do
    it "derives actions from both numerators and denominators, without the count suffix" do
      targets = [{ "numerator" => "purchase_count", "denominator" => "view_count" }]

      expect(described_class.for(targets)).to contain_exactly("purchase", "view")
    end

    it "excludes the default impression action and lists each action once" do
      targets = [
        { "numerator" => "view_count", "denominator" => "impression_count" },
        { "numerator" => "purchase_count", "denominator" => "view_count" },
      ]

      expect(described_class.for(targets)).to eq(%w[view purchase])
    end

    it "skips a target with no denominator" do
      expect(described_class.for([{ "numerator" => "purchase_count" }])).to eq(%w[purchase])
    end
  end

  describe ".count_columns" do
    it "starts with the default impression column and adds one count column per action" do
      expect(described_class.count_columns(%w[view add_to_cart])).to eq(%i[impression_count view_count add_to_cart_count])
    end
  end

  describe ".absent_column_warnings" do
    it "warns once when the numerator and denominator are the same absent column" do
      targets = [{ "name" => "same", "numerator" => "purchase_count", "denominator" => "purchase_count" }]

      expect(described_class.absent_column_warnings(targets, [])).to eq(["conversion_rate_targets['same']: no row has a positive purchase_count"])
    end
  end
end
