# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::SqrtLabelTransformer do
  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      dataset_builder: {},
      hyperparameters: {}
    )
  end

  describe ".call" do
    it "applies square root transformation to positive labels" do
      aggregated_data = [
        { raw_label: 100.0, product_id: "p1" },
        { raw_label: 25.0, product_id: "p2" },
        { raw_label: 4.0, product_id: "p3" },
        { raw_label: 1.0, product_id: "p4" },
      ]

      result = Ltr::DatasetAggregation::SqrtLabelTransformer.call(Ltr::Data::RowStore.from_rows(aggregated_data), config: config).to_a

      expect(result[0][:label]).to eq(10.0)
      expect(result[1][:label]).to eq(5.0)
      expect(result[2][:label]).to eq(2.0)
      expect(result[3][:label]).to eq(1.0)
    end

    it "handles zero labels" do
      aggregated_data = [
        { raw_label: 0.0, product_id: "p1" },
      ]

      result = Ltr::DatasetAggregation::SqrtLabelTransformer.call(Ltr::Data::RowStore.from_rows(aggregated_data), config: config).to_a

      expect(result[0][:label]).to eq(0.0)
    end

    it "preserves negative labels without transformation" do
      aggregated_data = [
        { raw_label: -5.0, product_id: "p1" },
        { raw_label: -100.0, product_id: "p2" },
      ]

      result = Ltr::DatasetAggregation::SqrtLabelTransformer.call(Ltr::Data::RowStore.from_rows(aggregated_data), config: config).to_a

      expect(result[0][:label]).to eq(-5.0)
      expect(result[1][:label]).to eq(-100.0)
    end
  end
end
