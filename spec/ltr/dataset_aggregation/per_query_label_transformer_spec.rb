# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::PerQueryLabelTransformer do
  let(:config) { instance_double(Ltr::ConfigLoader, label_transformer_settings: {}) }
  let(:rank_transformer) do
    Class.new(described_class) do
      private

        def query_labels(values)
          values.map { |value| values.count { |other| other < value } }
        end
    end
  end
  let(:interleaved_rows) do
    Ltr::Data::RowStore.from_rows([
      { qid: 1, raw_label: 0.3 },
      { qid: 2, raw_label: 5.0 },
      { qid: 1, raw_label: 0.1 },
      { qid: 2, raw_label: 4.0 },
    ])
  end

  describe ".call" do
    it "writes labels back to interleaved rows of the same query" do
      expect(rank_transformer.call(interleaved_rows, config: config).pluck(:label)).to eq([1, 1, 0, 0])
    end

    it "leaves raw_label untouched" do
      result = rank_transformer.call(interleaved_rows, config: config)

      expect(result.pluck(:raw_label)).to eq([0.3, 5.0, 0.1, 4.0])
    end

    it "returns the same RowStore" do
      result = rank_transformer.call(interleaved_rows, config: config)

      expect(result).to be(interleaved_rows)
    end

    it "raises without a :qid column" do
      expect {
        rank_transformer.call(Ltr::Data::RowStore.from_rows([{ raw_label: 1.0 }]), config: config)
      }.to raise_error(ArgumentError, /:qid/)
    end

    it "raises when a subclass does not define query_labels" do
      expect {
        described_class.call(Ltr::Data::RowStore.from_rows([{ qid: 1, raw_label: 1.0 }]), config: config)
      }.to raise_error(NotImplementedError, /query_labels/)
    end
  end
end
