# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::SqliteStaging do
  include_context "tmp_file_helper"

  let(:staging_root) { "staging" }
  let(:sqlite_settings) { {} }
  let(:additional_qid_fields) { [] }
  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      seed: 123,
      debug_mode?: false,
      dataset_aggregation: { "staging_root" => staging_root, "sqlite" => sqlite_settings },
      hit_ids_field: "query_response_hit_ids",
      query_id_field: "query_id",
      doc_id_field: "doc_id",
      dataset_builder: {
        "additional_qid_fields" => additional_qid_fields,
        "conversion_rate_targets" => [{ "name" => "ctr", "numerator" => "view_count", "weight" => 1.0, "nu" => 1.0 }],
      }
    )
  end
  let(:context) { Ltr::DatasetAggregation::DatasetBuilder::Context.build(config) }

  subject(:staging) { described_class.new(context) }

  after { staging.cleanup! }

  describe "the run directory" do
    it "creates it under a relative staging_root resolved against Ltr.config.root" do
      expect(staging.root).to eq(Ltr.config.root.join("staging"))
      expect(staging.path.to_s).to start_with(staging.root.to_s)
      expect(staging.path).to be_directory
      expect(staging.db_path.basename.to_s).to eq("ubi.sqlite3")
    end

    it "uses the system temp directory when staging_root is blank" do
      allow(config).to receive(:dataset_aggregation).and_return({ "staging_root" => nil })

      expect(staging.root).to eq(Pathname.new(Dir.tmpdir))
    end

    it "honours an absolute staging_root as given" do
      allow(config).to receive(:dataset_aggregation).and_return({ "staging_root" => Dir.pwd })

      expect(staging.root).to eq(Pathname.new(Dir.pwd))
    end
  end

  describe "#db", :sqlite3 do
    def pragma(name)
      staging.db.get_first_value("PRAGMA #{name}")
    end

    it "applies the scratch pragmas" do
      staging.create_schema!

      expect(pragma("page_size")).to eq(8192)
      expect(pragma("journal_mode")).to eq("off")
      expect(pragma("synchronous")).to eq(0)
      expect(pragma("temp_store")).to eq(1)
      expect(pragma("cache_size")).to eq(-(256 * 1024))
    end

    context "with configured sqlite settings" do
      let(:sqlite_settings) { { "page_size" => 16_384, "cache_size_mb" => 64 } }

      it "applies them instead of the defaults" do
        staging.create_schema!

        expect(pragma("page_size")).to eq(16_384)
        expect(pragma("cache_size")).to eq(-(64 * 1024))
      end
    end

    it "returns the same connection across calls" do
      expect(staging.db).to be(staging.db)
    end
  end

  describe "#create_schema!", :sqlite3 do
    def columns(table)
      staging.db.table_info(table).map { |column| column["name"] }
    end

    it "creates the staging tables with the fixed internal column names" do
      staging.create_schema!

      expect(columns("staged_queries"))
        .to eq(%w[query_id user_query timestamp doc_id original_position scores_json generated_json])
      expect(columns("staged_events")).to eq(%w[query_id doc_id action_name])
      expect(columns("staged_query_ids")).to eq(%w[query_id has_hit_ids])
    end

    context "with additional qid fields" do
      let(:additional_qid_fields) { ["market"] }

      it "appends one text column per field" do
        staging.create_schema!

        expect(columns("staged_queries").last).to eq("market")
        expect(staging.qid_field_names).to eq(["market"])
      end
    end
  end

  describe "#staged_bytes" do
    it "reports zero before the database file exists" do
      expect(staging.staged_bytes).to eq(0)
    end

    it "reports the file size once it does", :sqlite3 do
      staging.create_schema!

      expect(staging.staged_bytes).to be > 0
    end
  end

  describe "#cleanup!" do
    it "removes the whole run directory", :sqlite3 do
      staging.create_schema!
      path = staging.path

      staging.cleanup!

      expect(path).not_to exist
    end
  end

  describe "#log_failure_diagnostics", :sqlite3 do
    let(:logged) { [] }

    before do
      allow(Ltr.config.logger).to receive(:error) { |message| logged << message }
      staging.create_schema!
      staging.db.execute("INSERT INTO staged_events (query_id, doc_id, action_name) VALUES ('s1', 'd1', 'view')")
    end

    it "names the phase, the per-table counts and the deleted path" do
      staging.log_failure_diagnostics(:aggregation, StandardError.new("boom"))

      expect(logged.last).to include("phase=aggregation", "error=StandardError: boom")
      expect(logged.last).to include("staged_events=1", "staged_queries=0")
      expect(logged.last).to include("deleted: #{staging.path}")
    end

    it "omits tables that do not exist yet rather than failing" do
      staging.log_failure_diagnostics(:download, StandardError.new("boom"))

      expect(logged.last).not_to include("agg_summed")
    end

    it "includes the failing statement for a sqlite error" do
      error = Ltr::SqliteError.new("no such column", statement: "SELECT nope FROM staged_events", error_code: 1)

      staging.log_failure_diagnostics(:aggregation, error)

      expect(logged.last).to include("failing statement:\nSELECT nope FROM staged_events")
    end

    it "does not raise when the diagnostics themselves fail" do
      allow(staging).to receive(:staged_bytes).and_raise(Errno::ENOENT)

      expect { staging.log_failure_diagnostics(:aggregation, StandardError.new("boom")) }.not_to raise_error
      expect(logged.last).to include("diagnostics unavailable")
    end
  end
end
