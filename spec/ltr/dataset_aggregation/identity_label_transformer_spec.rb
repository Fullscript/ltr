# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::IdentityLabelTransformer do
  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      dataset_builder: {},
      hyperparameters: {}
    )
  end

  describe ".call" do
    it "accepts an empty RowStore that has a raw_label column" do
      empty_data = Ltr::Data::RowStore.new.tap { |store| store.add_column(:raw_label) }

      result = Ltr::DatasetAggregation::IdentityLabelTransformer.call(empty_data, config: config)

      expect(result).to be_empty
    end

    it "copies raw_label to label without transformation" do
      aggregated_data = [
        { raw_label: 100.5, product_id: "p1" },
        { raw_label: 50.0, product_id: "p2" },
        { raw_label: 0.0, product_id: "p3" },
        { raw_label: -5.0, product_id: "p4" },
      ]

      result = Ltr::DatasetAggregation::IdentityLabelTransformer.call(Ltr::Data::RowStore.from_rows(aggregated_data), config: config).to_a

      expect(result[0][:label]).to eq(100.5)
      expect(result[1][:label]).to eq(50.0)
      expect(result[2][:label]).to eq(0.0)
      expect(result[3][:label]).to eq(-5.0)
    end

    it "preserves raw_label values" do
      aggregated_data = [
        { raw_label: 42.0, product_id: "p1" },
      ]

      result = Ltr::DatasetAggregation::IdentityLabelTransformer.call(Ltr::Data::RowStore.from_rows(aggregated_data), config: config).to_a

      expect(result[0][:raw_label]).to eq(42.0)
      expect(result[0][:label]).to eq(42.0)
    end

    it "preserves other row data" do
      aggregated_data = [
        { raw_label: 10.0, product_id: "p1", qid: 1, feature1: 0.5 },
      ]

      result = Ltr::DatasetAggregation::IdentityLabelTransformer.call(Ltr::Data::RowStore.from_rows(aggregated_data), config: config).to_a

      expect(result[0][:product_id]).to eq("p1")
      expect(result[0][:qid]).to eq(1)
      expect(result[0][:feature1]).to eq(0.5)
    end
  end
end
