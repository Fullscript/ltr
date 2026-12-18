# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Features::FeatureEngineering do
  describe ".validate_methods!" do
    it "does not raise for valid methods" do
      expect { described_class.validate_methods!(%w[rank relative_score]) }.not_to raise_error
    end

    it "does not raise for empty methods" do
      expect { described_class.validate_methods!([]) }.not_to raise_error
    end

    it "does not raise for nil methods" do
      expect { described_class.validate_methods!(nil) }.not_to raise_error
    end

    it "raises ArgumentError for unknown methods" do
      expect {
        described_class.validate_methods!(%w[rank percentile])
      }.to raise_error(
        ArgumentError,
        "Unknown feature engineering method: percentile. Available methods: rank, relative_score"
      )
    end
  end

  describe ".derived_feature_names" do
    it "returns derived names for BM25 features" do
      features = %w[bm25_name bm25_brand cosine_similarity]
      methods = %w[rank relative_score]

      result = described_class.derived_feature_names(features, methods)

      expect(result).to contain_exactly(
        "bm25_name_rank", "bm25_name_relative_score",
        "bm25_brand_rank", "bm25_brand_relative_score"
      )
    end

    it "returns empty array when no methods specified" do
      features = %w[bm25_name bm25_brand]

      expect(described_class.derived_feature_names(features, [])).to eq([])
      expect(described_class.derived_feature_names(features, nil)).to eq([])
    end

    it "returns empty array when no engineerable features exist" do
      features = %w[cosine_similarity query_length_tokens]
      methods = %w[rank]

      expect(described_class.derived_feature_names(features, methods)).to eq([])
    end

    it "returns derived names for relevancy" do
      features = %w[relevancy bm25_name cosine_similarity]
      methods = %w[rank relative_score]

      result = described_class.derived_feature_names(features, methods)

      expect(result).to contain_exactly(
        "relevancy_rank", "relevancy_relative_score",
        "bm25_name_rank", "bm25_name_relative_score"
      )
    end
  end

  describe ".engineerable?" do
    it "accepts bm25-prefixed features and the additional engineered features" do
      expect(described_class.engineerable?("bm25_name")).to be(true)
      expect(described_class.engineerable?(:bm25_name)).to be(true)
      expect(described_class.engineerable?("relevancy")).to be(true)
    end

    it "rejects features that are neither bm25-prefixed nor additionally engineered" do
      expect(described_class.engineerable?("cosine_similarity")).to be(false)
    end

    it "rejects excluded features even when they match the bm25 prefix" do
      expect(described_class.engineerable?("bm25_fields_matched")).to be(false)
    end
  end

  describe ".compute_method" do
    it "ranks ties with gaps and distinguishes nonpositive scores from missing scores" do
      values = described_class.compute_method("rank", [5.0, 5.0, 2.0, 0.0, -2.0, nil, Float::NAN])

      expect(values).to match([1, 1, 3, -1, -1, be_nan, be_nan])
    end

    it "divides only present scores by the maximum and rounds to three places" do
      values = described_class.compute_method("relative_score", [6.0, 2.0, 0.0, -3.0, nil, Float::NAN])

      expect(values).to match([1.0, 0.333, 0.0, -0.5, be_nan, be_nan])
    end

    it "uses zero for every present relative score when no score is positive" do
      expect(described_class.compute_method("relative_score", [0.0, -2.0, nil])).to match([0.0, 0.0, be_nan])
    end
  end

  describe ".engineer_features" do
    include_context "tmp_file_helper"

    let(:config) do
      write_file("config.yml", "feature_engineering: [rank, relative_score]")
      Ltr::ConfigLoader.new(base_config_path: "config.yml", validate: false)
    end

    it "ranks qids that share a first character on their own" do
      rows = [
        { qid: "q-10", bm25_name: 0.9 },
        { qid: "q-11", bm25_name: 0.3 },
      ]

      result = described_class.engineer_features(Ltr::Data::RowStore.from_rows(rows), config).to_a

      expect(result.map { |row| row[:bm25_name_rank] }).to eq([1, 1])
    end

    it "rejects an array of rows when methods are configured" do
      rows = [{ qid: 0, bm25_name: 0.9 }]

      expect { described_class.engineer_features(rows, config) }
        .to raise_error(ArgumentError, "Aggregated data must be a RowStore")
    end

    it "computes rank and relative_score for BM25 features within each query group" do
      aggregated_data = [
        { qid: 0, bm25_name: 0.8, bm25_brand: 0.6 },
        { qid: 0, bm25_name: 0.2, bm25_brand: 0.0 },
        { qid: 0, bm25_name: 0.4, bm25_brand: 0.3 },
      ]

      result = described_class.engineer_features(Ltr::Data::RowStore.from_rows(aggregated_data), config).to_a

      expect(result[0][:bm25_name_rank]).to eq(1)
      expect(result[1][:bm25_name_rank]).to eq(3)
      expect(result[2][:bm25_name_rank]).to eq(2)

      expect(result[0][:bm25_name_relative_score]).to eq(1.0)
      expect(result[1][:bm25_name_relative_score]).to eq(0.25)
      expect(result[2][:bm25_name_relative_score]).to eq(0.5)

      expect(result[0][:bm25_brand_rank]).to eq(1)
      expect(result[1][:bm25_brand_rank]).to eq(-1)
      expect(result[2][:bm25_brand_rank]).to eq(2)

      expect(result[0][:bm25_brand_relative_score]).to eq(1.0)
      expect(result[1][:bm25_brand_relative_score]).to eq(0.0)
      expect(result[2][:bm25_brand_relative_score]).to eq(0.5)
    end

    it "processes each query group independently" do
      aggregated_data = [
        { qid: 0, bm25_name: 0.9 },
        { qid: 0, bm25_name: 0.3 },
        { qid: 1, bm25_name: 0.5 },
        { qid: 1, bm25_name: 0.8 },
      ]

      result = described_class.engineer_features(Ltr::Data::RowStore.from_rows(aggregated_data), config).to_a

      expect(result[0][:bm25_name_rank]).to eq(1)
      expect(result[1][:bm25_name_rank]).to eq(2)

      expect(result[2][:bm25_name_rank]).to eq(2)
      expect(result[3][:bm25_name_rank]).to eq(1)
    end

    it "handles all zero scores with rank -1" do
      aggregated_data = [
        { qid: 0, bm25_name: 0.0 },
        { qid: 0, bm25_name: 0.0 },
      ]

      result = described_class.engineer_features(Ltr::Data::RowStore.from_rows(aggregated_data), config).to_a

      expect(result[0][:bm25_name_rank]).to eq(-1)
      expect(result[1][:bm25_name_rank]).to eq(-1)
      expect(result[0][:bm25_name_relative_score]).to eq(0.0)
      expect(result[1][:bm25_name_relative_score]).to eq(0.0)
    end

    it "gives tied scores the same rank regardless of row order" do
      aggregated_data = [
        { qid: 0, bm25_name: 0.5 },
        { qid: 0, bm25_name: 0.9 },
        { qid: 0, bm25_name: 0.5 },
        { qid: 1, bm25_name: 0.5 },
        { qid: 1, bm25_name: 0.5 },
        { qid: 1, bm25_name: 0.9 },
      ]

      result = described_class.engineer_features(Ltr::Data::RowStore.from_rows(aggregated_data), config).to_a

      expect(result.map { |row| row[:bm25_name_rank] }).to eq([2, 1, 2, 2, 2, 1])
    end

    it "handles single item in query group" do
      aggregated_data = [
        { qid: 0, bm25_name: 0.5 },
      ]

      result = described_class.engineer_features(Ltr::Data::RowStore.from_rows(aggregated_data), config).to_a

      expect(result[0][:bm25_name_rank]).to eq(1)
      expect(result[0][:bm25_name_relative_score]).to eq(1.0)
    end

    it "gives NaN rank and relative_score to nil and NaN scores and keeps a real zero at -1 and 0.0" do
      aggregated_data = [
        { qid: 0, bm25_name: nil },
        { qid: 0, bm25_name: 0.5 },
        { qid: 0, bm25_name: 0.0 },
        { qid: 0, bm25_name: Float::NAN },
        { qid: 0, bm25_name: 0.25 },
      ]

      result = described_class.engineer_features(Ltr::Data::RowStore.from_rows(aggregated_data), config).to_a

      expect(result.map { |row| row[:bm25_name_rank] }.map { |value| value.try(:nan?) ? :nan : value }).to eq([:nan, 1, -1, :nan, 2])
      expect(result.map { |row| row[:bm25_name_relative_score] }.map { |value| value.try(:nan?) ? :nan : value }).to eq([:nan, 1.0, 0.0, :nan, 0.5])
    end

    it "returns data unchanged when no methods are configured" do
      write_file("empty.yml", "{}")
      empty_config = Ltr::ConfigLoader.new(base_config_path: "empty.yml", validate: false)
      rows = [{ qid: 0, bm25_name: 0.9 }]
      store = Ltr::Data::RowStore.from_rows(rows)

      expect(described_class.engineer_features(store, empty_config)).to be(store)
      expect(store.to_a).to eq(rows)
      expect(described_class.engineer_features(rows, empty_config)).to be(rows)
    end

    it "engineers relevancy but ignores other non-BM25 features" do
      aggregated_data = [
        { qid: 0, bm25_name: 0.9, relevancy: 4.0, cosine_similarity: 0.8 },
        { qid: 0, bm25_name: 0.3, relevancy: 8.0, cosine_similarity: 0.5 },
      ]

      result = described_class.engineer_features(Ltr::Data::RowStore.from_rows(aggregated_data), config).to_a

      expect(result.map { |row| row[:relevancy_rank] }).to eq([2, 1])
      expect(result[0].keys).not_to include(:cosine_similarity_rank, :cosine_similarity_relative_score)
    end

    it "engineers features for BM25 features present in all rows" do
      aggregated_data = [
        { qid: 0, bm25_name: 0.9 },
        { qid: 0, bm25_name: 0.3, bm25_brand: 0.6 },
      ]

      result = described_class.engineer_features(Ltr::Data::RowStore.from_rows(aggregated_data), config).to_a

      expect(result[0]).to include(:bm25_brand_rank, :bm25_brand_relative_score)
      expect(result[1]).to include(:bm25_brand_rank, :bm25_brand_relative_score)
    end

    it "does not add derived columns to an empty RowStore" do
      store = Ltr::Data::RowStore.new.set_column(:bm25_name, [])

      expect(described_class.engineer_features(store, config)).to be(store)
      expect(store.keys).to eq([:bm25_name])
    end

    it "engineers a RowStore in place, grouping by qid" do
      row_store = Ltr::Data::RowStore.from_rows([
        { qid: 0, bm25_name: 0.9, relevancy: 4.0, cosine_similarity: 0.8 },
        { qid: 0, bm25_name: 0.3, relevancy: 8.0, cosine_similarity: 0.5 },
        { qid: 1, bm25_name: 0.5, relevancy: 1.0, cosine_similarity: 0.1 },
      ])

      described_class.engineer_features(row_store, config)

      expect(row_store.pluck(:relevancy_rank)).to eq([2, 1, 1])
      expect(row_store.pluck(:relevancy_relative_score)).to eq([0.5, 1.0, 1.0])
      expect(row_store.pluck(:bm25_name_rank)).to eq([1, 2, 1])
      expect(row_store.keys).not_to include(:cosine_similarity_rank, :cosine_similarity_relative_score)
    end

    it "does not engineer features for bm25_fields_matched" do
      aggregated_data = [
        { qid: 0, bm25_name: 0.8, bm25_fields_matched: 3 },
        { qid: 0, bm25_name: 0.2, bm25_fields_matched: 1 },
      ]

      result = Ltr::Features::FeatureEngineering.engineer_features(Ltr::Data::RowStore.from_rows(aggregated_data), config).to_a

      expect(result[0]).to include(:bm25_name_rank, :bm25_name_relative_score)
      expect(result[0].keys).not_to include(:bm25_fields_matched_rank, :bm25_fields_matched_relative_score)
      expect(result[1].keys).not_to include(:bm25_fields_matched_rank, :bm25_fields_matched_relative_score)
    end
  end

  def field_value(item, name)
    item["fields"].find { |f| f["name"] == name }.fetch("value")
  end

  describe ".engineer_features_for_items" do
    it "adds derived features to items' fields arrays" do
      items = [
        { "id" => "item1", "fields" => [{ "name" => "bm25_name", "value" => 0.9 }] },
        { "id" => "item2", "fields" => [{ "name" => "bm25_name", "value" => 0.3 }] },
      ]

      feature_names = %w[bm25_name bm25_name_rank bm25_name_relative_score]
      described_class.engineer_features_for_items(items, feature_names)

      item1_fields = items[0]["fields"].to_h { |f| [f["name"], f["value"]] }
      item2_fields = items[1]["fields"].to_h { |f| [f["name"], f["value"]] }

      expect(item1_fields["bm25_name_rank"]).to eq(1)
      expect(item2_fields["bm25_name_rank"]).to eq(2)
      expect(item1_fields["bm25_name_relative_score"]).to eq(1.0)
      expect(item2_fields["bm25_name_relative_score"]).to eq(0.333)
    end

    it "reads a numeric string score as a number, as inference.py does" do
      items = [
        { "id" => "item1", "fields" => [{ "name" => "bm25_name", "value" => "0.9" }] },
        { "id" => "item2", "fields" => [{ "name" => "bm25_name", "value" => "0.3" }] },
      ]

      described_class.engineer_features_for_items(items, %w[bm25_name bm25_name_rank])

      ranks = items.map { |item| item["fields"].find { |f| f["name"] == "bm25_name_rank" }["value"] }
      expect(ranks).to eq([1, 2])
    end

    it "raises for a non-numeric string score" do
      items = [{ "id" => "item1", "fields" => [{ "name" => "bm25_name", "value" => "abc" }] }]

      expect {
        described_class.engineer_features_for_items(items, %w[bm25_name bm25_name_rank])
      }.to raise_error(ArgumentError, /abc/)
    end

    it "gives NaN rank and relative_score to an item that lacks the field or has a nil value, and adds no fields to an item with no fields" do
      items = [
        { "id" => "item1", "fields" => [{ "name" => "bm25_name", "value" => 0.8 }] },
        { "id" => "item2", "fields" => [{ "name" => "other", "value" => 1.0 }] },
        { "id" => "item3", "fields" => [{ "name" => "bm25_name", "value" => nil }] },
        { "id" => "item4", "fields" => [{ "name" => "bm25_name", "value" => 0.0 }] },
        { "id" => "item5", "fields" => [{ "name" => "bm25_name", "value" => 0.4 }] },
        { "id" => "item6" },
      ]

      described_class.engineer_features_for_items(items, %w[bm25_name bm25_name_rank bm25_name_relative_score])

      engineered = items.first(5).map { |item| %w[bm25_name_rank bm25_name_relative_score].map { |name| field_value(item, name) } }
      expect(engineered[0]).to eq([1, 1.0])
      expect(engineered[1].map(&:nan?)).to eq([true, true])
      expect(engineered[2].map(&:nan?)).to eq([true, true])
      expect(engineered[3]).to eq([-1, 0.0])
      expect(engineered[4]).to eq([2, 0.5])
      expect(items[5]).to eq({ "id" => "item6" })
    end

    it "returns items unchanged when no derived BM25 features in feature names" do
      items = [{ "id" => "item1", "fields" => [{ "name" => "bm25_name", "value" => 0.9 }] }]
      original_field_count = items[0]["fields"].length

      described_class.engineer_features_for_items(items, %w[bm25_name cosine_similarity])

      expect(items[0]["fields"].length).to eq(original_field_count)
    end

    it "returns items unchanged when items are empty" do
      result = described_class.engineer_features_for_items([], %w[bm25_name bm25_name_rank])

      expect(result).to eq([])
    end
  end

  describe ".detect_engineering_from_feature_names" do
    it "detects rank and relative_score methods from feature names" do
      feature_names = %w[bm25_name bm25_name_rank bm25_name_relative_score cosine_similarity]

      result = described_class.detect_engineering_from_feature_names(feature_names)

      expect(result).to eq("bm25_name" => %w[rank relative_score])
    end

    it "ignores a name that only contains a method suffix" do
      expect(described_class.detect_engineering_from_feature_names(["bm25_title_rank_extra"])).to eq({})
    end

    it "detects multiple base features" do
      feature_names = %w[bm25_name bm25_brand bm25_name_rank bm25_brand_rank]

      result = described_class.detect_engineering_from_feature_names(feature_names)

      expect(result).to eq("bm25_name" => %w[rank], "bm25_brand" => %w[rank])
    end

    it "returns empty hash when no derived BM25 features" do
      feature_names = %w[bm25_name cosine_similarity feature_store_score]

      result = described_class.detect_engineering_from_feature_names(feature_names)

      expect(result).to eq({})
    end

    it "ignores unengineered features that end with method suffixes" do
      feature_names = %w[some_feature_rank bm25_name bm25_name_rank]

      result = described_class.detect_engineering_from_feature_names(feature_names)

      expect(result).to eq("bm25_name" => %w[rank])
    end

    it "detects relevancy" do
      feature_names = %w[relevancy relevancy_rank relevancy_relative_score bm25_name_rank]

      result = described_class.detect_engineering_from_feature_names(feature_names)

      expect(result).to eq("relevancy" => %w[rank relative_score], "bm25_name" => %w[rank])
    end

    it "returns empty hash for empty feature list" do
      expect(described_class.detect_engineering_from_feature_names([])).to eq({})
    end
  end

  describe "relative_score for non-finite quotients" do
    def relative_scores(scores)
      items = scores.each_with_index.map do |score, idx|
        { "id" => "item#{idx}", "fields" => [{ "name" => "bm25_name", "value" => score }] }
      end
      described_class.engineer_features_for_items(items, %w[bm25_name bm25_name_relative_score])
      items.map { |item| item["fields"].find { |f| f["name"] == "bm25_name_relative_score" }.fetch("value") }
    end

    it "returns an infinite quotient as it is" do
      expect(relative_scores([-1e10, 1e-300])).to eq([-Float::INFINITY, 1.0])
    end

    it "returns NaN as it is for a single NaN score" do
      expect(relative_scores([Float::NAN]).first).to be_nan
    end
  end

  describe "shared cross-language fixture" do
    fixture_path = File.expand_path("../fixtures/feature_engineering.json", __dir__)
    fixture = JSON.parse(File.read(fixture_path))

    fixture.fetch("cases").each do |test_case|
      context "case: #{test_case.fetch("name")}" do
        let(:items) do
          test_case.fetch("scores").each_with_index.map do |score, idx|
            { "id" => "item#{idx}", "fields" => [{ "name" => "bm25_name", "value" => score }] }
          end
        end

        it "computes the expected rank and relative_score" do
          feature_names = %w[bm25_name bm25_name_rank bm25_name_relative_score]
          described_class.engineer_features_for_items(items, feature_names)

          ranks = items.map { |item| field_value(item, "bm25_name_rank") }
          relative_scores = items.map { |item| field_value(item, "bm25_name_relative_score") }

          expect(ranks.map { |value| value.try(:nan?) ? nil : value }).to eq(test_case.fetch("expected_rank"))
          expect(relative_scores).to all(be_a(Numeric))
          relative_scores.each_with_index do |value, idx|
            expected = test_case.fetch("expected_relative_score")[idx]
            if expected.nil?
              expect(value).to be_nan
            else
              expect(value).to be_within(1e-9).of(expected)
            end
          end
        end
      end
    end
  end
end
