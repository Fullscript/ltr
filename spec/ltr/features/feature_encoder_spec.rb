# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Features::FeatureEncoder do
  subject(:encoder) { described_class.new(context) }

  let(:context) { instance_double(Ltr::DatasetAggregation::DatasetBuilder::Context, doc_id_field: "product_id", one_hot_columns: []) }

  def store(rows)
    Ltr::Data::RowStore.from_rows(rows)
  end

  it "gives a row with a blank value 0 in every indicator column" do
    data = store([
      { qid: 1, product_id: "a", query_type: "brand" },
      { qid: 1, product_id: "b", query_type: "" },
      { qid: 2, product_id: "c", query_type: nil },
      { qid: 2, product_id: "d", query_type: "ingredient" },
    ])

    encoder.call(data)

    expect(data.pluck(:query_type_brand)).to eq([1, 0, 0, 0])
    expect(data.pluck(:query_type_ingredient)).to eq([0, 0, 0, 1])
  end

  it "records the names of the columns it creates on the context" do
    data = store([
      { qid: 1, product_id: "a", query_type: "brand" },
      { qid: 2, product_id: "b", query_type: "ingredient" },
    ])

    encoder.call(data)

    expect(context.one_hot_columns).to eq(["query_type_brand", "query_type_ingredient"])
  end

  it "leaves a string column that is blank in every row as it is" do
    data = store([{ qid: 1, product_id: "a", query_type: "" }, { qid: 2, product_id: "b", query_type: "" }])

    encoder.call(data)

    expect(data.keys).to eq([:qid, :product_id, :query_type])
    expect(context.one_hot_columns).to eq([])
  end

  it "raises InvalidDatasetError naming a column that mixes text with numbers" do
    data = store([
      { qid: 1, product_id: "a", size: "small" },
      { qid: 1, product_id: "b", size: 10 },
    ])

    expect { encoder.call(data) }.to raise_error(Ltr::InvalidDatasetError, /size/)
  end

  it "leaves a numeric column whose only text is the NaN token unencoded" do
    data = store([
      { qid: 1, product_id: "a", bm25_title: 1.5 },
      { qid: 1, product_id: "b", bm25_title: 2.0 },
      { qid: 1, product_id: "c", bm25_title: "NaN" },
    ])

    encoder.call(data)

    expect(data.keys).to eq([:qid, :product_id, :bm25_title])
  end

  it "encodes a string column whose first row is nil" do
    data = store([
      { qid: 1, product_id: "a", brand: nil },
      { qid: 1, product_id: "b", brand: "acme" },
    ])

    encoder.call(data)

    expect(data.keys).to eq([:qid, :product_id, :brand_acme])
    expect(data.pluck(:brand_acme)).to eq([0, 1])
  end
end
