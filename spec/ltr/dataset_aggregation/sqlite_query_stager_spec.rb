# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::SqliteQueryStager, :sqlite3 do
  include_context "tmp_file_helper"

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
      doc_id_field: "doc_id",
      dataset_builder: {
        "additional_qid_fields" => [],
        "conversion_rate_targets" => [{ "name" => "ctr", "numerator" => "view_count", "weight" => 1.0, "nu" => 1.0 }],
      }
    )
  end
  let(:context) { Ltr::DatasetAggregation::DatasetBuilder::Context.build(config) }
  let(:staging) { Ltr::DatasetAggregation::SqliteStaging.new(context) }

  after { staging.cleanup! }

  describe "#stage_queries" do
    it "stages has_hit_ids as 1 for a query with hit ids and 0 for a query without" do
      staging.create_schema!
      queries = [
        { "query_id" => "with", "user_query" => "shoes", "query_response_hit_ids" => ["a"], "query_attributes" => { "scores" => { "a" => {} } } },
        { "query_id" => "without", "user_query" => "boots", "query_response_hit_ids" => [], "query_attributes" => { "scores" => { "b" => {} } } },
      ]
      stager = described_class.new(
        staging: staging, context: context, batch_size: 10, logger: Ltr.config.logger,
        fetch: ->(_slice_query_ids, _search_after) { [queries, nil] }
      )

      stager.stage_queries(%w[with without])

      flags = staging.db.execute("SELECT query_id, has_hit_ids FROM staged_query_ids").to_h { |row| [row["query_id"], row["has_hit_ids"]] }
      expect(flags).to eq("with" => 1, "without" => 0)
    end

    context "with numeric scores on displayed and undisplayed documents" do
      let(:scores) do
        {
          "a" => { "bm25_name" => 2 },
          "b" => { "bm25_name" => 4, "is_mobile" => true },
          "c" => { "bm25_name" => "8" },
          "undisplayed" => { "bm25_name" => 10 },
        }
      end
      let(:query) do
        {
          "query_id" => "s1",
          "user_query" => "Shoes",
          "timestamp" => "2025-01-01T10:00:00Z",
          "query_response_hit_ids" => %w[a b b c],
          "query_attributes" => { "scores" => scores },
        }
      end

      def stage_request
        staging.create_schema!
        stager = described_class.new(
          staging: staging, context: context, batch_size: 10, logger: Ltr.config.logger,
          fetch: ->(_slice_query_ids, _search_after) { [[query], nil] }
        )
        stager.stage_queries(["s1"])
        staging.db.execute("SELECT doc_id, original_position, scores_json, generated_json FROM staged_queries ORDER BY rowid")
      end

      [
        [%w[rank], { "bm25_name_rank" => 2 }, { "bm25_name_rank" => 1 }],
        [%w[relative_score], { "bm25_name_relative_score" => 0.5 }, { "bm25_name_relative_score" => 1.0 }],
        [%w[rank relative_score], { "bm25_name_rank" => 2, "bm25_name_relative_score" => 0.5 },
          { "bm25_name_rank" => 1, "bm25_name_relative_score" => 1.0 }],
      ].each do |methods, a_values, b_values|
        context "with #{methods.join(" and ")} enabled" do
          let(:feature_engineering) { methods }

          it "stores raw score objects and keeps generated values in a separate column" do
            rows = stage_request.map do |row|
              generated_json = row["generated_json"]
              [row["doc_id"], row["original_position"], JSON.parse(row["scores_json"]), generated_json && JSON.parse(generated_json)]
            end

            expect(rows).to eq([
              ["a", 1, scores.fetch("a"), a_values],
              ["b", 2, scores.fetch("b"), b_values],
              ["c", 4, scores.fetch("c"), nil],
            ])
          end
        end
      end

      it "keeps plain raw JSON and no generated values when no methods are configured" do
        expect(stage_request.map { |row| row.values_at("scores_json", "generated_json") }).to eq([
          ['{"bm25_name":2}', nil], ['{"bm25_name":4,"is_mobile":true}', nil], ['{"bm25_name":"8"}', nil]
        ])
      end
    end

    it "warns about a record with no scores" do
      staging.create_schema!
      allow(Ltr.config.logger).to receive(:warn)
      queries = [
        { "query_id" => "bare", "user_query" => "shoes", "query_response_hit_ids" => ["a"], "query_attributes" => {} },
      ]
      stager = described_class.new(
        staging: staging, context: context, batch_size: 10, logger: Ltr.config.logger,
        fetch: ->(_slice_query_ids, _search_after) { [queries, nil] }
      )

      stager.stage_queries(%w[bare])

      expect(Ltr.config.logger).to have_received(:warn).with("Skipped 1 ubi_queries record(s) with no `scores`")
    end
  end
end
