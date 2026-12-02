# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::UbiQueryFields do
  describe ".hit_ids?" do
    it "is true for a non-empty array in the given field" do
      expect(described_class.hit_ids?({ "shown_ids" => %w[a] }, hit_ids_field: "shown_ids")).to be(true)
    end

    it "is false when the field is absent, empty or not an array" do
      [nil, [], "a"].each do |value|
        expect(described_class.hit_ids?({ "shown_ids" => value }, hit_ids_field: "shown_ids")).to be(false)
      end
      expect(described_class.hit_ids?({ "other" => %w[a] }, hit_ids_field: "shown_ids")).to be(false)
    end
  end

  describe ".qid_field_value" do
    it "returns the value as text, so 1 and \"1\" are one qid value" do
      expect(described_class.qid_field_value({ "shard" => 1 }, "shard", query_id_field: "query_id")).to eq("1")
      expect(described_class.qid_field_value({ "shard" => "1" }, "shard", query_id_field: "query_id")).to eq("1")
    end

    it "reads the field from the first ranked score entry like extract_field_value" do
      query = { "query_attributes" => { "scores" => { "a" => { "shard" => 2 } } } }

      expect(described_class.qid_field_value(query, "shard", query_id_field: "query_id")).to eq("2")
    end

    it "is nil when the value is missing or nil" do
      expect(described_class.qid_field_value({}, "shard", query_id_field: "query_id")).to be_nil
      expect(described_class.qid_field_value({ "shard" => nil }, "shard", query_id_field: "query_id")).to be_nil
    end
  end

  describe ".extract_field_value" do
    it "returns the top-level value when the record carries the key" do
      query = { "market" => "de", "query_attributes" => { "scores" => { "a" => { "market" => "fr" } } } }

      expect(described_class.extract_field_value(query, "market", query_id_field: "query_id")).to eq("de")
    end

    it "falls back to the first ranked score entry" do
      query = { "query_attributes" => { "scores" => { "a" => { "market" => "fr" }, "b" => { "market" => "it" } } } }

      expect(described_class.extract_field_value(query, "market", query_id_field: "query_id")).to eq("fr")
    end

    it "returns nil when neither place has the field" do
      query = { "query_attributes" => { "scores" => { "a" => { "bm25" => 1.0 } } } }

      expect(described_class.extract_field_value(query, "market", query_id_field: "query_id")).to be_nil
    end

    it "returns nil when the scores are empty or missing" do
      expect(described_class.extract_field_value({ "query_attributes" => { "scores" => {} } }, "market", query_id_field: "query_id")).to be_nil
      expect(described_class.extract_field_value({}, "market", query_id_field: "query_id")).to be_nil
    end
  end

  describe ".scores_by_doc" do
    it "returns the scores hash" do
      query = { "query_attributes" => { "scores" => { "a" => { "bm25" => 1.0 } } } }

      expect(described_class.scores_by_doc(query, query_id_field: "query_id")).to eq("a" => { "bm25" => 1.0 })
    end

    it "returns nil when query_attributes is missing or has no scores" do
      expect(described_class.scores_by_doc({}, query_id_field: "query_id")).to be_nil
      expect(described_class.scores_by_doc({ "query_attributes" => {} }, query_id_field: "query_id")).to be_nil
    end

    it "raises InvalidDatasetError naming the query when query_attributes is not a hash" do
      query = { "query_id" => "q1", "query_attributes" => "{}" }

      expect { described_class.scores_by_doc(query, query_id_field: "query_id") }
        .to raise_error(Ltr::InvalidDatasetError, /query "q1".*query_attributes must be a hash, got String/)
    end

    it "raises InvalidDatasetError naming the query when scores is not a hash" do
      [{ "scores" => "{}" }, { "scores" => [] }].each do |query_attributes|
        query = { "query_id" => "q1", "query_attributes" => query_attributes }

        expect { described_class.scores_by_doc(query, query_id_field: "query_id") }
          .to raise_error(Ltr::InvalidDatasetError, /query "q1".*query_attributes.scores must be a hash, got #{query_attributes["scores"].class}/)
      end
    end
  end
end
