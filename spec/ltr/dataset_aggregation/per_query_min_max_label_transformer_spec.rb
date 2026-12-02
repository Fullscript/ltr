# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::PerQueryMinMaxLabelTransformer do
  include_context "per_query_label_rows"

  let(:settings) { {} }
  let(:config) { instance_double(Ltr::ConfigLoader, label_transformer_settings: settings) }

  def labels_for(values_by_qid)
    described_class.call(rows_for(values_by_qid), config: config).pluck(:label)
  end

  describe ".call" do
    it "maps each query's lowest raw label to 0 and its highest to 1" do
      expect(labels_for(1 => [0.81, 0.98, 1.15, 0.81])).to eq([0.0, 0.5, 1.0, 0.0])
    end

    it "rescales each query on its own range" do
      labels = labels_for(1 => [0.8, 1.0], 2 => [10.0, 20.0, 15.0])

      expect(labels).to eq([0.0, 1.0, 0.0, 1.0, 0.5])
    end

    it "labels a query whose raw labels are all equal 0" do
      expect(labels_for(1 => [0.81, 0.81, 0.81])).to eq([0.0, 0.0, 0.0])
    end

    context "with a configured range" do
      let(:settings) { { "range" => [1, 3] } }

      it "maps each query onto low to high" do
        expect(labels_for(1 => [0.81, 0.98, 1.15])).to eq([1.0, 2.0, 3.0])
      end

      it "labels a query whose raw labels are all equal low" do
        expect(labels_for(1 => [0.81, 0.81])).to eq([1.0, 1.0])
      end
    end

    [1, [0], [0, 1, 2], [1, 1], [2, 1], ["0", 1], [-1, 1]].each do |range|
      context "with range #{range.inspect}" do
        let(:settings) { { "range" => range } }

        it "raises a configuration error" do
          expect {
            described_class.call(rows_for(1 => [1.0, 2.0]), config: config)
          }.to raise_error(Ltr::ConfigurationError, /label_transformer.range must be \[low, high\] with 0 <= low < high/)
        end
      end
    end
  end
end
