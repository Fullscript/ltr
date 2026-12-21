# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::SqliteAggregator, :sqlite3 do
  include_context "tmp_file_helper"

  let(:conversion_rate_targets) do
    [
      { "name" => "ctr", "numerator" => "view_count", "denominator" => "impression_count", "weight" => 1.0, "nu" => 1.0 },
      { "name" => "cvr", "numerator" => "purchase_count", "weight" => 1.0, "nu" => 1.0 },
    ]
  end
  let(:additional_qid_fields) { [] }
  let(:dataset_builder_overrides) { {} }
  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      seed: 123,
      debug_mode?: false,
      feature_engineering: [],
      dataset_aggregation: { "staging_root" => "staging", "sqlite" => {} },
      hit_ids_field: "query_response_hit_ids",
      query_id_field: "query_id",
      doc_id_field: "doc_id",
      dataset_builder: {
        "additional_qid_fields" => additional_qid_fields,
        "conversion_rate_targets" => conversion_rate_targets,
      }.merge(dataset_builder_overrides)
    )
  end

  let(:context) { Ltr::DatasetAggregation::DatasetBuilder::Context.build(config) }
  let(:staging) { Ltr::DatasetAggregation::SqliteStaging.new(context) }
  let(:db) { staging.db }

  let(:staged_queries) do
    [
      ["s1", "red shoes", "2025-01-01T10:00:00Z", "prodA", 1, '{"bm25_name":1.0}'],
      ["s1", "red shoes", "2025-01-01T10:00:00Z", "prodB", 3, '{"bm25_name":0.4}'],
      ["s1", "red shoes", "2025-01-01T10:00:00Z", "prodC", 4, '{"bm25_name":0.1}'],
      ["s2", "red shoes", "2025-01-02T10:00:00Z", "prodA", 1, '{"bm25_name":2.0}'],
      ["s3", "hats", "2025-01-02T11:00:00Z", "prodX", 1, '{"bm25_name":3.0}'],
    ]
  end

  let(:staged_events) do
    [
      ["s1", "prodA", "view"],
      ["s1", "prodA", "view"],
      ["s1", "prodB", "purchase"],
      ["s1", "prodUnranked", "view"],
      ["s2", "prodA", "view"],
    ]
  end

  before { stage!(staging) }

  after { staging.cleanup! }

  subject(:read_sql) { described_class.call(config, staging, context) }

  def read_rows
    db.execute(read_sql).map { |row| row.except(*row.keys.grep(Integer)) }
  end

  def stage!(target)
    target.create_schema!
    staged_queries.each do |row|
      target.db.execute("INSERT INTO staged_queries (query_id, user_query, timestamp, doc_id, original_position, scores_json) VALUES (?, ?, ?, ?, ?, ?)", row)
    end
    staged_events.each do |row|
      target.db.execute("INSERT INTO staged_events (query_id, doc_id, action_name) VALUES (?, ?, ?)", row)
    end
    staged_queries.map(&:first).uniq.each do |query_id|
      target.db.execute("INSERT INTO staged_query_ids (query_id, has_hit_ids) VALUES (?, 1)", [query_id])
    end
  end

  describe "the aggregate" do
    it "logs the aggregated row count and database size" do
      allow(Ltr.config.logger).to receive(:info)

      read_sql

      expect(Ltr.config.logger).to have_received(:info)
        .with(/\ASqlite aggregation produced 2 aggregated rows \([1-9]\d* bytes staged\)\z/)
    end

    it "produces one row per examined (query group, document), in first-appearance order" do
      expect(read_rows).to eq([
        { "qid" => 1, "user_query" => "red shoes", "doc_id" => "prodA", "original_position" => 1,
          "scores_json" => '{"bm25_name":2.0}', "generated_json" => nil, "impression_count" => 2, "view_count" => 2, "purchase_count" => 0 },
        { "qid" => 1, "user_query" => "red shoes", "doc_id" => "prodB", "original_position" => 3,
          "scores_json" => '{"bm25_name":0.4}', "generated_json" => nil, "impression_count" => 1, "view_count" => 0, "purchase_count" => 1 },
      ])
    end

    it "keeps the summed counts as integers" do
      row = read_rows.first

      expect(row.values_at("impression_count", "view_count", "purchase_count")).to all(be_an(Integer))
    end
  end

  describe "shadowed scores" do
    let(:staged_queries) do
      super().tap do |rows|
        rows[0][-1] = '{"view_count":99}'
        rows[1][-1] = '[{"qid":42}]'
        rows[3][-1] = "{invalid"
      end
    end

    before do
      db.execute("UPDATE staged_queries SET generated_json = ? WHERE query_id = ?", ['{"qid":42}', "s1"])
    end

    it "finds only reserved names from raw score objects, even if that request loses" do
      read_sql

      expect(db.execute("SELECT name FROM agg_shadowed_scores").pluck("name")).to eq(["view_count"])
    end
  end

  describe "events of a query kept with no staged rows" do
    let(:staged_events) { super() + [["unscored", "prodA", "view"], ["nohits", "prodA", "view"]] }

    before do
      db.execute("INSERT INTO staged_query_ids (query_id, has_hit_ids) VALUES (?, ?)", ["unscored", 1])
      db.execute("INSERT INTO staged_query_ids (query_id, has_hit_ids) VALUES (?, ?)", ["nohits", 0])
    end

    it "counts only the events of the query with no hit ids as dropped" do
      allow(Ltr.config.logger).to receive(:info)

      read_sql

      expect(Ltr.config.logger).to have_received(:info).with("Dropped 1 event(s) whose query is not in the query set")
    end
  end

  describe "events whose query is not staged" do
    let(:staged_events) { super() + [["gone", "prodA", "view"], ["gone", "prodB", "view"]] }

    it "logs how many staged events were dropped for that reason" do
      allow(Ltr.config.logger).to receive(:info)

      read_sql

      expect(Ltr.config.logger).to have_received(:info).with("Dropped 2 event(s) whose query is not in the query set")
    end
  end

  describe "cascade examination" do
    it "emits nothing, and no qid, for a query group with no cascade action" do
      read_sql

      expect(read_rows.pluck("user_query")).not_to include("hats")
      expect(db.execute("SELECT user_query, qid FROM agg_qids").map(&:values)).to eq([["red shoes", 1]])
    end
  end

  describe "with cascade_cutoff off" do
    let(:dataset_builder_overrides) { { "cascade_cutoff" => false } }

    it "keeps a document below the deepest cascade action with zero impressions" do
      expect(read_rows.map { |row| row.values_at("doc_id", "impression_count", "original_position", "scores_json") })
        .to eq([
          ["prodA", 2, 1, '{"bm25_name":2.0}'],
          ["prodB", 1, 3, '{"bm25_name":0.4}'],
          ["prodC", 0, 4, '{"bm25_name":0.1}'],
        ])
    end

    it "numbers query groups as with the cut-off on, and still skips a group with no cascade action" do
      read_sql

      expect(db.execute("SELECT user_query, qid FROM agg_qids").map(&:values)).to eq([["red shoes", 1]])
    end

    it "runs no downsampling stage without a ratio" do
      allow(Ltr.config.logger).to receive(:info)

      read_sql

      expect(Ltr.config.logger).not_to have_received(:info).with(/stage downsample_negatives/)
    end

    context "with a negative_downsample_ratio" do
      let(:dataset_builder_overrides) { { "cascade_cutoff" => false, "negative_downsample_ratio" => 0.5 } }
      let(:staged_queries) do
        super() + [
          ["s1", "red shoes", "2025-01-01T10:00:00Z", "prodD", 5, '{"bm25_name":0.05}'],
          ["s1", "red shoes", "2025-01-01T10:00:00Z", "prodE", 6, '{"bm25_name":0.01}'],
        ]
      end

      it "keeps ceil(ratio x positives) hash-ranked negatives per query group" do
        rows = read_rows

        expect(rows.length).to eq(3)
        expect(rows.pluck("doc_id").first(2)).to eq(%w[prodA prodB])
        negatives = rows.select { |row| row["impression_count"].zero? }
        expect(negatives.length).to eq(1)
        expect(%w[prodC prodD prodE]).to include(negatives.first["doc_id"])
      end

      context "with ranks too close for a float to tell apart" do
        let(:dataset_builder_overrides) { { "cascade_cutoff" => false, "negative_downsample_ratio" => 0.5 } }
        let(:staged_queries) do
          [
            ["s1", "red shoes", "2025-01-01T10:00:00Z", "prodA", 1, '{"bm25_name":1.0}'],
            ["s1", "red shoes", "2025-01-01T10:00:00Z", "prodB", 3, '{"bm25_name":0.4}'],
            ["s1", "red shoes", "2025-01-01T10:00:00Z", "prodC", 4, '{"bm25_name":0.1}'],
            ["s1", "red shoes", "2025-01-01T10:00:00Z", "prodD", 5, '{"bm25_name":0.05}'],
            ["s1", "red shoes", "2025-01-01T10:00:00Z", "prodE", 6, '{"bm25_name":0.01}'],
          ]
        end

        it "keeps the negative with the lowest exact rank, not the lowest doc id" do
          ranks = { "prodC" => 4_611_686_018_427_387_905, "prodD" => 4_611_686_018_427_387_904, "prodE" => 4_611_686_018_427_387_906 }
          allow(Ltr::DatasetAggregation::NegativeRank).to receive(:for) { |_seed, _key, doc_id| ranks.fetch(doc_id) }

          negatives = read_rows.select { |row| row["impression_count"].zero? }

          expect(negatives.pluck("doc_id")).to eq(["prodD"])
        end
      end

      context "with more negatives than the cap" do
        let(:dataset_builder_overrides) { { "cascade_cutoff" => false, "negative_downsample_ratio" => 5 } }
        let(:staged_queries) do
          super() + (1..20).map { |n| ["s1", "red shoes", "2025-01-01T10:00:00Z", "prodN#{n}", 6 + n, '{"bm25_name":0.0}'] }
        end

        it "draws the same 10 of 23 negatives on every run with the same top-level seed" do
          picks = Array.new(2) do
            run_staging = Ltr::DatasetAggregation::SqliteStaging.new(context)
            stage!(run_staging)
            described_class.call(config, run_staging, context)
            run_staging.db.execute("SELECT doc_id FROM agg_summed WHERE impression_count = 0 ORDER BY doc_id").flatten
          ensure
            run_staging&.cleanup!
          end

          expect(picks.first.length).to eq(10)
          expect(picks.first).to eq(picks.last)
        end
      end

      it "runs it as its own stage" do
        allow(Ltr.config.logger).to receive(:info)

        read_sql

        expect(Ltr.config.logger).to have_received(:info).with(/stage downsample_negatives/)
      end
    end
  end

  describe "the staged tables" do
    it "drops the event and query id tables during aggregation" do
      read_sql

      %w[staged_events staged_query_ids agg_actions agg_examined].each do |table|
        expect { db.execute("SELECT 1 FROM #{table}") }.to raise_error(SQLite3::SQLException, /no such table/)
      end
    end

    it "keeps score text only in staged_queries", :aggregate_failures do
      examined_columns = nil
      allow(Ltr.config.logger).to receive(:info) do |message|
        examined_columns = db.table_info("agg_examined").pluck("name") if message.start_with?("Sqlite aggregation stage agg_examined:")
      end

      read_sql

      latest_columns = db.table_info("agg_latest").pluck("name")
      expect(examined_columns).to include("source_position")
      expect(examined_columns).not_to include("scores_json", "generated_json")
      expect(latest_columns).to include("source_position")
      expect(latest_columns).not_to include("scores_json", "generated_json")
      expect(db.table_info("staged_queries").pluck("name")).to include("scores_json", "generated_json")
    end

    it "loads the winning scores" do
      sql = read_sql
      expect(db.table_info("staged_queries")).not_to be_empty

      rows = Ltr::DatasetAggregation::AggregatedSqliteLoader.call(staging, sql, context)

      expect(rows.to_a.map { |row| row.values_at(:doc_id, :bm25_name) }).to eq([["prodA", 2.0], ["prodB", 0.4]])
    end

    it "loads the same aggregate on repeated calls" do
      sql = read_sql
      loader = Ltr::DatasetAggregation::AggregatedSqliteLoader.new(staging, sql, context)

      first = loader.call.to_a
      expect(loader.call.to_a).to eq(first)
      expect(first.map { |row| row.values_at(:doc_id, :bm25_name) }).to eq([["prodA", 2.0], ["prodB", 0.4]])
    end

    it "logs their row counts before dropping them" do
      allow(Ltr.config.logger).to receive(:info)

      read_sql

      expect(Ltr.config.logger).to have_received(:info)
        .with("Aggregating 5 query-document rows and 5 event rows from 3 query records")
    end
  end

  describe "with an additional qid field" do
    let(:additional_qid_fields) { ["market"] }

    before do
      db.execute("UPDATE staged_queries SET market = 'de' WHERE query_id = 's1'")
      db.execute("UPDATE staged_queries SET market = NULL WHERE query_id = 's2'")
    end

    it "groups a NULL value with other NULLs and joins it back" do
      rows = read_rows

      expect(rows.map { |row| row.values_at("user_query", "market", "doc_id", "qid") })
        .to eq([["red shoes", "de", "prodA", 1], ["red shoes", "de", "prodB", 1], ["red shoes", nil, "prodA", 2]])
    end
  end

  describe "a failing statement" do
    before { db.execute("CREATE TABLE agg_actions (query_id TEXT)") }

    it "is wrapped in a sqlite error carrying its full text, the stage and the code" do
      expect { read_sql }.to raise_error(Ltr::SqliteError) { |error|
        expect(error.message).to include("stage agg_actions", "already exists")
        expect(error.statement).to include("CREATE TABLE agg_actions AS")
        expect(error.error_code).to eq(SQLite3::Constants::ErrorCode::ERROR)
      }
    end
  end
end
