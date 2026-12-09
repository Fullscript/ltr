# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::SqliteQueryStager, :sqlite3 do
  include_context "tmp_file_helper"

  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      seed: 123,
      debug_mode?: false,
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
