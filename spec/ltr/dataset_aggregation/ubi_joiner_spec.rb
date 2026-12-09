# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::DatasetBuilder::UbiJoiner do
  let(:context) do
    instance_double(
      Ltr::DatasetAggregation::DatasetBuilder::Context,
      query_id_field: "query_id",
      doc_id_field: "doc_id",
      hit_ids_field: "query_response_hit_ids",
      cascade_actions: %w[view],
      logger: Logger.new(nil)
    )
  end

  def query(query_id, timestamp)
    { "query_id" => query_id, "user_query" => "Vitamin C", "timestamp" => timestamp, "query_attributes" => { "scores" => { "b" => {} } }, "query_response_hit_ids" => ["b"] }
  end

  def event(query_id, doc_id)
    { "query_id" => query_id, "action_name" => "view", "event_attributes" => { "doc_id" => doc_id } }
  end

  describe "#call" do
    it "keeps the first record when two queries share a query_id, as the newest-first loader returns them" do
      queries = [query("q1", "2024-01-02"), query("q1", "2024-01-01")]

      joined = described_class.new(context).call(queries, [event("q1", "b")])

      expect(joined.map { |row| row["timestamp"] }).to eq(["2024-01-02"])
      expect(joined.first["events"]).to eq([{ "action_name" => "view", "doc_id" => "b" }])
    end

    it "joins an event to the query whose id is the same text, whatever type each index stores" do
      joined = described_class.new(context).call([query("7", "2024-01-01")], [event(7, "b")])

      expect(joined.first["events"]).to eq([{ "action_name" => "view", "doc_id" => "b" }])
    end

    it "treats an Integer and a String query_id as one query when it keeps the first record" do
      joined = described_class.new(context).call([query(7, "2024-01-02"), query("7", "2024-01-01")], [event("7", "b")])

      expect(joined.map { |row| row["timestamp"] }).to eq(["2024-01-02"])
    end

    it "keeps an older record when the newest one has no scores hash" do
      newest = query("q1", "2024-01-02").merge("query_attributes" => {})
      older = query("q1", "2024-01-01").merge("query_attributes" => { "scores" => { "b" => {} } })

      joined = described_class.new(context).call([newest, older], [event("q1", "b")])

      expect(joined.map { |row| row["timestamp"] }).to eq(["2024-01-01"])
    end

    it "logs the dropped duplicates on their own line" do
      logger = instance_double(Logger, info: nil, warn: nil)
      allow(context).to receive(:logger).and_return(logger)

      described_class.new(context).call([query("q1", "2024-01-02"), query("q1", "2024-01-01")], [event("q1", "b")])

      expect(logger).to have_received(:info).with("Query cleaning: 2 -> 1 (1 removed)")
      expect(logger).to have_received(:warn).with(/Skipped 1 ubi_queries record\(s\) repeating an already-seen query_id; kept the newest record for each/)
    end

    it "drops a record with no hit ids and logs one summary line with its id" do
      logger = instance_double(Logger, info: nil, warn: nil)
      allow(context).to receive(:logger).and_return(logger)
      no_hits = query("q1", "2024-01-01").merge("query_response_hit_ids" => [])

      joined = described_class.new(context).call([no_hits, query("q2", "2024-01-01")], [event("q1", "b"), event("q2", "b")])

      expect(joined.pluck("query_id")).to eq(["q2"])
      expect(logger).to have_received(:warn).with("Skipped 1 ubi_queries record(s) with no query_response_hit_ids (first: q1)")
      expect(logger).to have_received(:warn).once.with(/no query_response_hit_ids/)
    end

    it "lists only the first 10 query ids in the summary line" do
      logger = instance_double(Logger, info: nil, warn: nil)
      allow(context).to receive(:logger).and_return(logger)
      no_hits = Array.new(12) { |i| query("q#{i}", "2024-01-01").merge("query_response_hit_ids" => []) }

      described_class.new(context).call(no_hits + [query("ok", "2024-01-01")], [event("ok", "b")])

      expect(logger).to have_received(:warn)
        .with("Skipped 12 ubi_queries record(s) with no query_response_hit_ids (first: q0, q1, q2, q3, q4, q5, q6, q7, q8, q9)")
    end

    it "raises when every record has no hit ids" do
      no_hits = query("q1", "2024-01-01").except("query_response_hit_ids")

      expect { described_class.new(context).call([no_hits], [event("q1", "b")]) }
        .to raise_error(ArgumentError, "No ubi_queries record has query_response_hit_ids. Check dataset_builder.hit_ids_field.")
    end

    it "logs the records dropped for having no scores on their own line" do
      logger = instance_double(Logger, info: nil, warn: nil)
      allow(context).to receive(:logger).and_return(logger)
      no_scores = query("q1", "2024-01-01").merge("query_attributes" => {})

      described_class.new(context).call([no_scores, query("q2", "2024-01-01")], [event("q2", "b")])

      expect(logger).to have_received(:warn).with("Skipped 1 ubi_queries record(s) with no `scores`")
    end

    it "drops a record with a blank query_id" do
      joined = described_class.new(context).call([query("", "2024-01-01")], [event("", "b")])

      expect(joined).to be_empty
    end
  end
end
