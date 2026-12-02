# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Features::EnrichedColumnEncoder do
  let(:base_columns) { ["qid", "product_id", "label", "split"] }
  let(:base_rows) do
    [
      { "qid" => 1, "product_id" => "d1", "label" => 1, "split" => "train" },
      { "qid" => 1, "product_id" => "d2", "label" => 0, "split" => "test" },
      { "qid" => 2, "product_id" => "d3", "label" => 0, "split" => "test" },
    ]
  end

  def encode(enriched_columns)
    rows = base_rows.each_with_index.map do |row, index|
      row.merge(enriched_columns.transform_values { |values| values[index] })
    end
    df = Rover::DataFrame.new(rows)
    described_class.call(df, base_columns:, doc_id_field: "product_id")
  end

  it "replaces a text column with one int flag per value" do
    df, names = encode("brand" => ["acme", "zeta", "acme"])

    expect(df.keys).to eq(base_columns + ["brand_acme", "brand_zeta"])
    expect(df["brand_acme"].to_a).to eq([1, 0, 1])
    expect(df["brand_zeta"].to_a).to eq([0, 1, 0])
    expect(df["brand_acme"].type).to eq(:int64)
    expect(names).to eq(["brand_acme", "brand_zeta"])
  end

  it "logs how many flags each text column becomes" do
    allow(Ltr.config.logger).to receive(:info)

    encode("brand" => ["acme", "zeta", "acme"], "size" => ["1.5", nil, "1.5"])

    expect(Ltr.config.logger).to have_received(:info).with("EnrichedColumnEncoder: column 'brand' becomes 2 flags")
    expect(Ltr.config.logger).to have_received(:info).with("EnrichedColumnEncoder: column 'size' becomes 1 flag")
  end

  it "gives 0 in every flag to a row whose value is nil" do
    df, = encode("brand" => ["acme", nil, nil])

    expect(df["brand_acme"].to_a).to eq([1, 0, 0])
  end

  it "encodes a string column of numbers" do
    df, names = encode("size" => ["1.5", "2", "1.5"])

    expect(names).to eq(["size_1.5", "size_2"])
    expect(df["size_1.5"].to_a).to eq([1, 0, 1])
  end

  it "does not encode a column that was in the dataset before enrichment" do
    df, names = encode("brand" => ["acme", "zeta", "acme"])

    expect(df["split"].to_a).to eq(["train", "test", "test"])
    expect(names).not_to include("split_train")
  end

  it "leaves float columns alone and returns no names when there is no text column" do
    df, names = encode("popularity" => [1.0, 2.5, Float::NAN])

    expect(df.keys).to eq(base_columns + ["popularity"])
    expect(names).to eq([])
  end

  it "raises ArgumentError naming a flag that has the name of an existing column" do
    expect { encode("brand" => ["acme", "zeta", "acme"], "brand_acme" => [1.0, 2.0, 3.0]) }
      .to raise_error(ArgumentError, /brand_acme/)
  end

  it "raises ArgumentError when two columns give the same flag name" do
    expect { encode("a" => ["b_c", "b_c", "b_c"], "a_b" => ["c", "c", "c"]) }
      .to raise_error(ArgumentError, /a_b_c/)
  end

  it "keeps a column of blank strings as no flags and drops the column" do
    df, names = encode("brand" => ["", "", ""])

    expect(names).to eq([])
    expect(df.keys).to eq(base_columns)
  end

  describe "distinct value limit" do
    def encode_distinct(count)
      values = (1..count).map { |n| "v#{n}" } + ["", nil]
      rows = values.each_with_index.map { |value, index| { "qid" => 1, "product_id" => "d#{index}", "split" => "train", "brand" => value } }
      described_class.call(Rover::DataFrame.new(rows), base_columns: ["qid", "product_id", "split"], doc_id_field: "product_id")
    end

    before { allow(Ltr.config.logger).to receive(:warn) }

    it "does not warn for 9 distinct values" do
      encode_distinct(9)

      expect(Ltr.config.logger).not_to have_received(:warn)
    end

    it "warns with the column and the count for 10 distinct values" do
      encode_distinct(10)

      expect(Ltr.config.logger).to have_received(:warn).with(/brand.*10/)
    end

    it "warns and does not raise for 99 distinct values" do
      expect { encode_distinct(99) }.not_to raise_error
      expect(Ltr.config.logger).to have_received(:warn).with(/brand.*99/)
    end

    it "raises ArgumentError naming the column and the count for 100 distinct values" do
      expect { encode_distinct(100) }.to raise_error(ArgumentError, /brand.*100.*Drop the column or bucket/)
    end

    it "raises before it encodes or logs the flag count" do
      allow(Ltr::Features::FeatureEncoder).to receive(:new).and_call_original
      allow(Ltr.config.logger).to receive(:info)

      expect { encode_distinct(100) }.to raise_error(ArgumentError)
      expect(Ltr::Features::FeatureEncoder).not_to have_received(:new)
      expect(Ltr.config.logger).not_to have_received(:info).with(/becomes/)
    end
  end
end
