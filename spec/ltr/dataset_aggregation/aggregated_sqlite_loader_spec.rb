# frozen_string_literal: true

require "spec_helper"
require "active_support/core_ext/array/access"

RSpec.describe Ltr::DatasetAggregation::AggregatedSqliteLoader, :sqlite3 do
  include_context "tmp_file_helper"

  let(:conversion_rate_targets) do
    [
      { "name" => "ctr", "numerator" => "view_count", "denominator" => "impression_count", "weight" => 1.0, "nu" => 1.0 },
      { "name" => "cvr", "numerator" => "purchase_count", "weight" => 1.0, "nu" => 1.0 },
    ]
  end
  let(:doc_id_field) { "product_id" }
  let(:feature_engineering) { [] }
  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      seed: 123,
      debug_mode?: false,
      feature_engineering: feature_engineering,
      dataset_aggregation: { "staging_root" => "staging", "sqlite" => {} },
      hit_ids_field: "query_response_hit_ids",
      query_id_field: "query_id",
      doc_id_field: doc_id_field,
      dataset_builder: {
        "additional_qid_fields" => [],
        "conversion_rate_targets" => conversion_rate_targets,
      }
    )
  end

  let(:context) { Ltr::DatasetAggregation::DatasetBuilder::Context.build(config) }
  let(:staging) { Ltr::DatasetAggregation::SqliteStaging.new(context) }

  let(:aggregate_rows) do
    [
      [0, "red shoes", "prodA", 1, '{"bm25_name":2.0,"relevancy":6.0}', 2, 2, 0, nil],
      [1, "boots", "prodD", 2, '{"bm25_name":0.9,"bm25_brand":0.3}', 1, 1, 1, nil],
    ]
  end

  let(:read_sql) { "SELECT * FROM aggregate ORDER BY rowid" }

  before do
    staging.db.execute(<<~SQL)
      CREATE TABLE aggregate (
        qid INTEGER, user_query TEXT, doc_id TEXT, original_position INTEGER,
        scores_json TEXT, impression_count INTEGER, view_count INTEGER, purchase_count INTEGER, generated_json TEXT
      );
    SQL
    aggregate_rows.each do |row|
      staging.db.execute("INSERT INTO aggregate VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)", row)
    end
  end

  after { staging.cleanup! }

  subject(:store) { described_class.call(staging, read_sql, context) }

  it "inserts the keys in the ruby engine's order" do
    expect(store.keys).to eq([
      :qid, :user_query, :product_id, :query_length_tokens, :original_position,
      :impression_count, :view_count, :purchase_count,
      :bm25_name, :relevancy, :bm25_fields_matched, :bm25_brand
    ])
  end

  it "names the document column after the configured doc id field" do
    expect(store.pluck(:product_id)).to eq(["prodA", "prodD"])
  end

  it "unpacks the scores back into feature columns" do
    expect(store.to_a.first).to include(bm25_name: 2.0, relevancy: 6.0)
  end

  it "recomputes the derived features from the unpacked scores" do
    expect(store.to_a.first).to include(query_length_tokens: 2, bm25_fields_matched: 1)
    expect(store.to_a[1]).to include(query_length_tokens: 1, bm25_fields_matched: 2)
  end

  it "carries every count column through" do
    expect(store.to_a[1]).to include(impression_count: 1, view_count: 1, purchase_count: 1)
  end

  describe "a score named like the doc id field" do
    let(:doc_id_field) { "bm25_brand" }

    it "keeps the doc id and counts only the kept scores in bm25_fields_matched" do
      expect(store.to_a.second).to include(bm25_brand: "prodD", bm25_fields_matched: 1)
    end
  end

  describe "a boolean, nil, hash or array score" do
    let(:aggregate_rows) do
      [[0, "red shoes", "prodA", 1, '{"bm25_name":false,"bm25_flag":true,"is_mobile":true,"is_pc":false,"relevancy":null,"rank":{"x":1},"tags":[1],"query_type":"brand","bm25_brand":0.5}', 1, 1, 0, nil]]
    end

    it "turns a boolean into 1 or 0 and makes no column for a nil, hash or array" do
      expect(store.keys).not_to include(:relevancy, :rank, :tags)
      expect(store.to_a.first).to include(bm25_name: 0, bm25_flag: 1, is_mobile: 1, is_pc: 0, bm25_brand: 0.5, query_type: "brand")
    end

    it "counts a true bm25 score in bm25_fields_matched and not a false one" do
      expect(store.to_a.first[:bm25_fields_matched]).to eq(2)
    end
  end

  describe "an unparseable or absent scores payload" do
    let(:aggregate_rows) { [[0, "red shoes", "prodA", 1, nil, 1, 1, 0, nil]] }

    it "yields no score columns rather than failing" do
      expect(store.to_a.first[:bm25_fields_matched]).to eq(0)
    end
  end

  context "with rank enabled and generated values on only one row" do
    let(:feature_engineering) { %w[rank] }
    let(:aggregate_rows) do
      [
        [0, "red shoes", "prodA", 1, '{"bm25_name":2,"bm25_name_rank":42,"bm25_name_relative_score":0.7,"bm25_ghost_rank":9,"view_count":99}', 1, 1, 0, '{"bm25_name_rank":2}'],
        [0, "red shoes", "prodB", 2, '{"bm25_name":"9","bm25_name_rank":42}', 1, 0, 0, nil],
      ]
    end

    it "uses only the generated rank and counts BM25 families from raw scores" do
      expect(store.to_a.first).to include(bm25_name: 2, bm25_name_rank: 2, bm25_name_relative_score: 0.7, bm25_fields_matched: 2, view_count: 1)
      expect(store.to_a.second).to include(bm25_name: "9", bm25_name_rank: nil, bm25_fields_matched: 1)
      expect(store.keys).not_to include(:bm25_ghost_rank)
    end
  end

  describe "a count column the read statement does not select" do
    let(:read_sql) { "SELECT qid, user_query, doc_id, original_position, scores_json, impression_count, view_count FROM aggregate" }

    it "raises immediately" do
      expect { store }.to raise_error(KeyError, /purchase_count/)
    end
  end

  describe "an empty aggregate" do
    let(:aggregate_rows) { [] }

    it "returns an empty store" do
      expect(store.length).to eq(0)
    end
  end
end
