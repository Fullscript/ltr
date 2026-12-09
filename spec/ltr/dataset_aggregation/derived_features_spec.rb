# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::DerivedFeatures do
  describe ".query_length_tokens" do
    it "counts whitespace-separated tokens, ignoring repeated and surrounding spaces" do
      expect(described_class.query_length_tokens("  red   running shoes ")).to eq(3)
    end

    it "is zero for a nil or blank query" do
      expect([nil, "", "   "].map { |query| described_class.query_length_tokens(query) }).to eq([0, 0, 0])
    end
  end

  describe ".scalar_scores" do
    it "keeps integers, floats and text, zero and negatives included" do
      scores = { "a" => 0, "b" => -1.5, "c" => 3, "d" => "brand", "e" => "" }

      expect(described_class.scalar_scores(scores)).to eq(scores)
    end

    it "turns true into 1 and false into 0" do
      scores = { "a" => true, "b" => false, "c" => 2.0 }

      expect(described_class.scalar_scores(scores)).to eq("a" => 1, "b" => 0, "c" => 2.0)
    end

    it "drops nil, hashes and arrays" do
      scores = { "a" => nil, "d" => {}, "e" => [1], "f" => 2.0 }

      expect(described_class.scalar_scores(scores)).to eq("f" => 2.0)
    end
  end

  describe ".bm25_fields_matched" do
    it "counts a true bm25 score and not a false one" do
      scores = described_class.scalar_scores("bm25_name" => true, "bm25_brand" => false, "bm25_title" => 0.0)

      expect(described_class.bm25_fields_matched(scores)).to eq(1)
    end
  end

  describe ".score_columns" do
    it "returns each scalar score under its symbol name, then bm25_fields_matched" do
      scores = { "bm25_name" => 1.0, "brand" => "acme", "flag" => true, "off" => false, "note" => nil }

      expect(described_class.score_columns(scores)).to eq(bm25_name: 1.0, brand: "acme", flag: 1, off: 0, bm25_fields_matched: 1)
    end

    it "returns bm25_fields_matched of zero when there are no scores" do
      expect(described_class.score_columns({})).to eq(bm25_fields_matched: 0)
    end

    it "leaves out each normalized score the block marks, and counts bm25 fields from the rest" do
      scores = { "bm25_name" => 1.0, "bm25_brand" => 2.0, "flag" => true }
      dropped = []

      columns = described_class.score_columns(scores) do |name, _|
        dropped << name
        name == "bm25_brand"
      end

      expect(columns).to eq(bm25_name: 1.0, flag: 1, bm25_fields_matched: 1)
      expect(dropped).to eq(%w[bm25_name bm25_brand flag])
    end
  end

  describe ".bm25_fields_matched" do
    it "counts a field family once however many bm25 variants of it scored" do
      scores = { "bm25_name" => 1.0, "bm25_name_ngram" => 0.5, "bm25_brand" => 2.0 }

      expect(described_class.bm25_fields_matched(scores)).to eq(2)
    end

    it "ignores bm25 scores that are zero, negative or nil" do
      scores = { "bm25_name" => 0, "bm25_brand" => -1.0, "bm25_title" => nil, "bm25_ingredient" => 0.1 }

      expect(described_class.bm25_fields_matched(scores)).to eq(1)
    end

    it "ignores scores that do not start with bm25_" do
      expect(described_class.bm25_fields_matched("cosine_similarity" => 0.9, "relevancy" => 3.0)).to eq(0)
    end

    it "does not count its own bm25_fields_matched output as a field" do
      expect(described_class.bm25_fields_matched("bm25_fields_matched" => 3, "bm25_name" => 1.0)).to eq(1)
    end

    it "accepts symbol keys" do
      expect(described_class.bm25_fields_matched(bm25_name: 1.0, bm25_brand: 1.0)).to eq(2)
    end
  end
end
