# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::QuantileLabelTransformer do
  describe ".call" do
    context "with default label_quantiles" do
      let(:config) do
        instance_double(
          Ltr::ConfigLoader,
          dataset_builder: {},
          hyperparameters: {}
        )
      end

      it "defaults to 10 quantiles" do
        aggregated_data = (1..50).map do |i|
          { raw_label: i.to_f * 10, product_id: "p#{i}" }
        end

        result = Ltr::DatasetAggregation::QuantileLabelTransformer.call(Ltr::Data::RowStore.from_rows(aggregated_data), config: config).to_a

        max_label = result.pluck(:label).max
        expect(max_label).to eq(9)
      end
    end

    context "with custom label_quantiles" do
      let(:config) do
        instance_double(
          Ltr::ConfigLoader,
          dataset_builder: { "label_quantiles" => 4 },
          hyperparameters: {}
        )
      end

      it "maps labels to quantile buckets" do
        aggregated_data = [
          { raw_label: 100.0, product_id: "p1" },
          { raw_label: 50.0, product_id: "p2" },
          { raw_label: 10.0, product_id: "p3" },
          { raw_label: 1.0, product_id: "p4" },
          { raw_label: 0.0, product_id: "p5" },
        ]

        result = Ltr::DatasetAggregation::QuantileLabelTransformer.call(Ltr::Data::RowStore.from_rows(aggregated_data), config: config).to_a

        expect(result[4][:label]).to eq(0)

        positive_labels = result[0..3].pluck(:label)
        expect(positive_labels).to all(be > 0)
        expect(positive_labels.max).to eq(3)
      end

      it "handles all zero labels by mapping everything to 0" do
        aggregated_data = [
          { raw_label: 0.0, product_id: "p1" },
          { raw_label: 0.0, product_id: "p2" },
        ]

        result = Ltr::DatasetAggregation::QuantileLabelTransformer.call(Ltr::Data::RowStore.from_rows(aggregated_data), config: config).to_a

        expect(result[0][:label]).to eq(0)
        expect(result[1][:label]).to eq(0)
      end

      it "handles negative labels as zero" do
        aggregated_data = [
          { raw_label: -5.0, product_id: "p1" },
          { raw_label: 10.0, product_id: "p2" },
        ]

        result = Ltr::DatasetAggregation::QuantileLabelTransformer.call(Ltr::Data::RowStore.from_rows(aggregated_data), config: config).to_a

        expect(result[0][:label]).to eq(0)
        expect(result[1][:label]).to be > 0
      end
    end

    context "with an invalid label_quantiles" do
      let(:config) do
        instance_double(
          Ltr::ConfigLoader,
          dataset_builder: { "label_quantiles" => 2 },
          hyperparameters: {}
        )
      end

      it "raises a configuration error instead of a float domain error during thresholds" do
        aggregated_data = [
          { raw_label: 10.0, product_id: "p1" },
          { raw_label: 20.0, product_id: "p2" },
        ]

        expect do
          Ltr::DatasetAggregation::QuantileLabelTransformer.call(Ltr::Data::RowStore.from_rows(aggregated_data), config: config).to_a
        end.to raise_error(Ltr::ConfigurationError, /must be an integer of at least 3/)
      end
    end

    context "with threshold edges" do
      def config_for(label_quantiles)
        instance_double(Ltr::ConfigLoader, dataset_builder: { "label_quantiles" => label_quantiles }, hyperparameters: {})
      end

      it "picks evenly spread cut points from a sample when there are more distinct labels than groups" do
        rows = (1..200).map { |i| { raw_label: i.to_f, product_id: "p#{i}" } }

        result = described_class.call(Ltr::Data::RowStore.from_rows(rows), config: config_for(5)).to_a
        labels = result.to_h { |row| [row[:raw_label], row[:label]] }

        expect(labels.values_at(1.0, 65.0, 66.0, 130.0, 131.0, 195.0, 196.0)).to eq([1, 1, 2, 2, 3, 3, 4])
      end

      it "does not count a zero label as a positive value" do
        rows = [0.0, 0.0, 0.0, 1.0, 2.0, 3.0, 4.0, 5.0, 6.0].each_with_index.map { |raw, i| { raw_label: raw, product_id: "p#{i}" } }

        result = described_class.call(Ltr::Data::RowStore.from_rows(rows), config: config_for(4)).to_a

        expect(result.map { |row| row[:label] }).to eq([0, 0, 0, 1, 1, 1, 2, 2, 3])
      end

      it "uses every distinct label as a threshold when their count equals label_quantiles minus one" do
        rows = ([1.0] + [2.0] * 100 + [3.0]).each_with_index.map { |raw, i| { raw_label: raw, product_id: "p#{i}" } }

        result = described_class.call(Ltr::Data::RowStore.from_rows(rows), config: config_for(4)).to_a

        expect(result.map { |row| row[:label] }).to eq([1] + [2] * 100 + [3])
      end
    end
  end

  describe ".label_quantiles_from" do
    it "accepts the minimum label_quantiles" do
      expect(described_class.label_quantiles_from({ "label_quantiles" => 3 })).to eq(3)
    end
  end
end
