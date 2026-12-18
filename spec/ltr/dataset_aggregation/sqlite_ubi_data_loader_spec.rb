# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::SqliteUbiDataLoader, :opensearch, :sqlite3 do
  include_context "tmp_file_helper"

  let(:conversion_rate_targets) do
    [
      { "name" => "ctr", "numerator" => "view_count", "weight" => 1.0, "nu" => 1.0 },
      { "name" => "cvr", "numerator" => "purchase_count", "denominator" => "view_count", "weight" => 1.0, "nu" => 1.0 },
    ]
  end
  let(:additional_qid_fields) { [] }
  let(:hit_ids_field) { "query_response_hit_ids" }
  let(:query_id_field) { "query_id" }
  let(:batch_size) { 10 }
  let(:dataset_builder_settings) do
    {
      "additional_qid_fields" => additional_qid_fields,
      "conversion_rate_targets" => conversion_rate_targets,
    }
  end
  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      seed: 123,
      debug_mode?: false,
      feature_engineering: [],
      custom_filters: nil,
      dataset_aggregation: { "staging_root" => "staging", "sqlite" => {} },
      hit_ids_field: hit_ids_field,
      query_id_field: query_id_field,
      doc_id_field: "product_id",
      dataset_builder: dataset_builder_settings,
      config: { "dataset_builder" => dataset_builder_settings },
      ubi_data_loader: {
        "n_events" => 100,
        "batch_size" => batch_size,
        "max_days_ago" => 30,
        "index" => { "queries" => "ubi_queries", "events" => "ubi_events" },
        "opensearch" => { "url" => "http://opensearch.example.com", "username" => nil, "password" => nil },
      }
    )
  end

  let(:context) { Ltr::DatasetAggregation::DatasetBuilder::Context.build(config) }
  let(:staging) { Ltr::DatasetAggregation::SqliteStaging.new(context) }

  let(:ubi_events) do
    [
      event("s1", "prodA", "view"),
      event("s1", "prodB", "purchase"),
      event("s2", "prodA", "view"),
    ]
  end

  let(:query_documents) do
    [
      {
        "query_id" => "s1",
        "user_query" => "  Red Shoes ",
        "timestamp" => "2025-01-01T10:00:00Z",
        "query_attributes" => {
          "scores" => {
            "prodA" => { "bm25_name" => 1.0 },
            "prodBad" => {},
            "prodB" => { "bm25_name" => 0.4 },
          },
        },
        "query_response_hit_ids" => %w[prodA prodBad prodB],
      },
      {
        "query_id" => "s2",
        "user_query" => "hats",
        "timestamp" => "2025-01-02T10:00:00Z",
        "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 2.0 } } },
        "query_response_hit_ids" => %w[prodA],
      },
    ]
  end

  def event(query_id, doc_id, action_name)
    {
      "query_id" => query_id,
      "action_name" => action_name,
      "event_attributes" => { "product_id" => doc_id },
    }
  end

  let(:opensearch_client) { instance_double(OpenSearch::Client) }

  before do
    allow(Ltr.config).to receive(:opensearch_connect_options).and_return({})
    allow(OpenSearch::Client).to receive(:new).and_return(opensearch_client)
    allow(opensearch_client).to receive(:search) { |**args| search(**args) }
  end

  after { staging.cleanup! }

  def search(index:, body:)
    documents = (index == "ubi_events") ? filtered_events(body) : filtered_queries(body)
    page(documents, body)
  end

  def filtered_events(body)
    actions = terms_values(body, :action_name)
    ubi_events.select { |event| actions.include?(event["action_name"]) }
  end

  def filtered_queries(body)
    ids = terms_values(body, query_id_field)
    query_documents.select { |query| ids.include?(query[query_id_field]) }
  end

  def terms_values(body, field)
    filter = body.dig(:query, :bool, :filter).find { |clause| clause[:terms]&.key?(field) }
    raise "no terms filter on #{field.inspect} in #{body.inspect}" unless filter

    filter[:terms][field]
  end

  def page(documents, body)
    offset = body[:search_after]&.first || 0
    hits = documents[offset, body[:size]].to_a.each_with_index.map do |document, index|
      { "_source" => document.slice(*body[:_source].map(&:to_s)), "sort" => [offset + index + 1] }
    end

    { "hits" => { "hits" => hits } }
  end

  def stage!
    described_class.call(config, staging, context)
  end

  def rows(sql)
    staging.db.execute(sql)
  end

  describe "the staged events" do
    it "stages one row per event with a query id and a document id" do
      stage!

      expect(rows("SELECT query_id, doc_id, action_name FROM staged_events").map(&:values))
        .to eq([["s1", "prodA", "view"], ["s1", "prodB", "purchase"], ["s2", "prodA", "view"]])
    end

    it "drops an event with no query id or no document id" do
      ubi_events << event("", "prodC", "view") << event("s3", nil, "view")

      stage!

      expect(staging.db.get_first_value("SELECT count(*) FROM staged_events")).to eq(3)
      expect(rows("SELECT DISTINCT query_id FROM staged_queries").map(&:values).flatten).to eq(["s1", "s2"])
    end
  end

  describe "when dataset_builder.query_id_field is overridden" do
    let(:query_id_field) { "session_id" }
    let(:ubi_config) { build_ubi_config("query_id_field" => query_id_field, "doc_id_field" => "product_id") }
    let(:ubi_events) do
      [
        Ltr::Ubi.event(config: ubi_config, query_id: "s1", action_name: "view", doc_id: "prodA", timestamp: "2025-01-01T10:00:00Z"),
        Ltr::Ubi.event(config: ubi_config, query_id: "s1", action_name: "purchase", doc_id: "prodB", timestamp: "2025-01-01T10:00:01Z"),
      ]
    end
    let(:query_documents) do
      [
        Ltr::Ubi.query(config: ubi_config, query_id: "s1", user_query: "red shoes", timestamp: "2025-01-01T10:00:00Z",
          scores: { "prodA" => { "bm25_name" => 1.0 }, "prodB" => { "bm25_name" => 0.4 } }, hit_ids: %w[prodA prodB]),
      ]
    end

    it "stages the events and joins them to their queries" do
      stage!

      expect(rows("SELECT query_id, doc_id, action_name FROM staged_events").map(&:values))
        .to eq([["s1", "prodA", "view"], ["s1", "prodB", "purchase"]])
      expect(rows("SELECT DISTINCT query_id FROM staged_queries").map(&:values).flatten).to eq(["s1"])
    end
  end

  describe "the staged queries" do
    it "expands each record into one row per scored document, in rowid order" do
      stage!

      expect(rows("SELECT query_id, user_query, doc_id, original_position, scores_json FROM staged_queries ORDER BY rowid").map(&:values))
        .to eq([
          ["s1", "red shoes", "prodA", 1, '{"bm25_name":1.0}'],
          ["s1", "red shoes", "prodB", 3, '{"bm25_name":0.4}'],
          ["s2", "hats", "prodA", 1, '{"bm25_name":2.0}'],
        ])
    end

    it "leaves a gap in the positions for an entry with no usable scores" do
      stage!

      expect(rows("SELECT original_position FROM staged_queries WHERE query_id = 's1' ORDER BY rowid").map(&:values).flatten)
        .to eq([1, 3])
    end

    it "takes positions from query_response_hit_ids when the record has them" do
      query_documents.first["query_response_hit_ids"] = %w[prodB prodBad prodA]

      stage!

      expect(rows("SELECT doc_id, original_position FROM staged_queries WHERE query_id = 's1' ORDER BY rowid").map(&:values))
        .to eq([["prodA", 3], ["prodB", 1]])
    end

    it "skips a record with no query_response_hit_ids, logs one summary line with its id and counts it" do
      query_documents.first.delete("query_response_hit_ids")
      allow(Ltr.config.logger).to receive(:warn)

      stage!

      expect(rows("SELECT DISTINCT query_id FROM staged_queries").map(&:values).flatten).to eq(["s2"])
      expect(Ltr.config.logger).to have_received(:warn).with("Skipped 1 ubi_queries record(s) with no query_response_hit_ids (first: s1)").once
    end

    it "skips a record with an empty query_response_hit_ids" do
      query_documents.first["query_response_hit_ids"] = []

      allow(Ltr.config.logger).to receive(:warn)

      stage!

      expect(rows("SELECT DISTINCT query_id FROM staged_queries").map(&:values).flatten).to eq(["s2"])
      expect(Ltr.config.logger).to have_received(:warn).with(/Skipped 1 ubi_queries record\(s\) with no query_response_hit_ids/)
    end

    it "skips a later record of a query_id whose first record had no hit ids" do
      query_documents.first.delete("query_response_hit_ids")
      query_documents.insert(1, query_documents.first.merge("query_response_hit_ids" => %w[prodA]))

      allow(Ltr.config.logger).to receive(:warn)

      stage!

      expect(Ltr.config.logger).to have_received(:warn).with(/Skipped 1 ubi_queries record\(s\) with no query_response_hit_ids/)
      expect(Ltr.config.logger).to have_received(:warn).with(/Skipped 1 ubi_queries record\(s\) repeating an already-seen query_id/)
      expect(rows("SELECT DISTINCT query_id FROM staged_queries").map(&:values).flatten).to contain_exactly("s2")
    end

    it "raises when no record has query_response_hit_ids" do
      query_documents.each { |query| query.delete("query_response_hit_ids") }

      expect { stage! }.to raise_error(ArgumentError, "No ubi_queries record has query_response_hit_ids. Check dataset_builder.hit_ids_field.")
    end

    context "when dataset_builder.hit_ids_field is overridden" do
      let(:hit_ids_field) { "shown_ids" }

      it "requests the configured field and takes positions from it" do
        query_documents.each { |query| query["shown_ids"] = query.delete("query_response_hit_ids") }
        query_documents.first["shown_ids"] = %w[prodB prodBad prodA]

        stage!

        expect(opensearch_client).to have_received(:search)
          .with(index: "ubi_queries", body: hash_including(_source: array_including("shown_ids")))
          .at_least(:once)
        expect(rows("SELECT doc_id, original_position FROM staged_queries WHERE query_id = 's1' ORDER BY rowid").map(&:values))
          .to eq([["prodA", 3], ["prodB", 1]])
      end
    end

    it "drops a record whose user query is blank" do
      query_documents.first["user_query"] = "   "

      stage!

      expect(rows("SELECT DISTINCT query_id FROM staged_queries").map(&:values).flatten).to eq(["s2"])
    end

    it "drops a record with a blank user query even when query_attributes is not a hash" do
      query_documents.first["user_query"] = nil
      query_documents.first["query_attributes"] = "x"

      stage!

      expect(rows("SELECT DISTINCT query_id FROM staged_queries").map(&:values).flatten).to eq(["s2"])
    end

    it "drops a record with no scores hash" do
      query_documents.first["query_attributes"] = {}

      stage!

      expect(rows("SELECT DISTINCT query_id FROM staged_queries").map(&:values).flatten).to eq(["s2"])
    end

    it "drops a record with no query_attributes" do
      query_documents.first.delete("query_attributes")

      stage!

      expect(rows("SELECT DISTINCT query_id FROM staged_queries").map(&:values).flatten).to eq(["s2"])
    end

    it "logs what it staged" do
      allow(Ltr.config.logger).to receive(:info)

      stage!

      expect(Ltr.config.logger).to have_received(:info).with("Staged 3 cascade-action event rows, 2 unique query IDs")
      expect(Ltr.config.logger).to have_received(:info).with("Staged 3 query-document rows from 2 query records")
    end

    context "with an additional qid field" do
      let(:additional_qid_fields) { ["market"] }

      it "stages the top-level value when the record carries the key" do
        query_documents.first["market"] = "de"

        stage!

        expect(rows("SELECT DISTINCT query_id, market FROM staged_queries ORDER BY rowid").map(&:values))
          .to eq([["s1", "de"], ["s2", nil]])
      end

      it "falls back to the first ranked score entry" do
        query_documents.first.dig("query_attributes", "scores")["prodA"]["market"] = "fr"

        stage!

        expect(rows("SELECT DISTINCT market FROM staged_queries WHERE query_id = 's1'").map(&:values).flatten)
          .to eq(["fr"])
      end
    end
  end

  describe "the duplicate query_id guard" do
    let(:duplicate) do
      {
        "query_id" => "s1",
        "user_query" => "red shoes",
        "timestamp" => "2025-01-01T09:00:00Z",
        "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 9.9 }, "prodZ" => { "bm25_name" => 8.8 } } },
        "query_response_hit_ids" => %w[prodA prodZ],
      }
    end

    before { query_documents.insert(1, duplicate) }

    it "stages no rows for the repeated record and keeps the first one's" do
      stage!

      expect(rows("SELECT doc_id, scores_json FROM staged_queries WHERE query_id = 's1' ORDER BY rowid").map(&:values))
        .to eq([["prodA", '{"bm25_name":1.0}'], ["prodB", '{"bm25_name":0.4}']])
      expect(rows("SELECT doc_id FROM staged_queries WHERE doc_id = 'prodZ'")).to be_empty
    end

    it "counts it and warns that the newest record was kept" do
      allow(Ltr.config.logger).to receive(:warn)

      stage!

      expect(Ltr.config.logger).to have_received(:warn)
        .with("Skipped 1 ubi_queries record(s) repeating an already-seen query_id; kept the newest record for each")
    end

    context "when the duplicate arrives in a later page" do
      let(:batch_size) { 1 }

      it "counts the duplicate and does not stage it" do
        allow(Ltr.config.logger).to receive(:warn)

        stage!

        expect(Ltr.config.logger).to have_received(:warn)
          .with(/Skipped 1 ubi_queries record\(s\) repeating an already-seen query_id/).once
        expect(staging.db.get_first_value("SELECT count(*) FROM staged_queries WHERE query_id = 's1'")).to eq(2)
      end
    end
  end

  describe "events pagination" do
    let(:batch_size) { 2 }
    let(:tied_events) do
      (1..4).map { |number| event("s#{number}", "prodA", "view").merge("timestamp" => "t", "_doc" => number) }
    end

    before do
      allow(opensearch_client).to receive(:search) do |index:, body:|
        (index == "ubi_events") ? tie_sensitive_page(body) : { "hits" => { "hits" => [] } }
      end
    end

    def tie_sensitive_page(body)
      sort_keys = body[:sort].map { |clause| clause.keys.first.to_s }
      after = body[:search_after]
      hits = tied_events
        .map { |document|
          { "_source" => document.slice(*body[:_source].map(&:to_s)), "sort" => sort_keys.map { |key| document[key] } }
        }
        .select { |hit| after.nil? || (hit["sort"] <=> after) == 1 }
        .first(body[:size])

      { "hits" => { "hits" => hits } }
    end

    it "stages every event tied on the timestamp across a page boundary" do
      stage!

      expect(rows("SELECT query_id FROM staged_events ORDER BY rowid").map(&:values).flatten)
        .to eq(["s1", "s2", "s3", "s4"])
    end
  end

  describe "when no event survives the filter" do
    let(:ubi_events) { [] }

    it "stages no queries and does not query OpenSearch for them" do
      allow(Ltr.config.logger).to receive(:info)

      stage!

      expect(Ltr.config.logger).to have_received(:info).with("Staged 0 query-document rows from 0 query records")
      expect(staging.db.get_first_value("SELECT count(*) FROM staged_queries")).to eq(0)
      expect(opensearch_client).not_to have_received(:search).with(index: "ubi_queries", body: anything)
    end
  end

  describe "when no event has the doc id field" do
    let(:ubi_events) { [event("s1", "prodA", "view"), event("s2", "prodA", "view")].map { |e| e.merge("event_attributes" => { "item_id" => "a" }) } }

    it "raises an error that names the field and the config key" do
      expect { stage! }.to raise_error(ArgumentError, /product_id.*dataset_builder\.doc_id_field/m)
    end
  end

  describe "when only some events lack the doc id field" do
    let(:ubi_events) { [event("s1", "prodA", "view"), event("s2", "prodA", "view").merge("event_attributes" => {})] }

    it "stages the others without raising" do
      stage!

      expect(rows("SELECT query_id FROM staged_events").map(&:values).flatten).to eq(["s1"])
    end
  end

  describe "validation" do
    it "raises when no cascade action can be derived" do
      allow(config).to receive(:config).and_return({ "dataset_builder" => { "conversion_rate_targets" => [] } })

      expect { stage! }.to raise_error(Ltr::ConfigurationError, /conversion_rate_targets must be a non-empty array/)
    end

    it "raises when the start date is after the end date" do
      expect { described_class.call(config, staging, context, start_date: Date.current, end_date: 1.day.ago.to_date) }
        .to raise_error(ArgumentError, "Start date cannot be after end date")
    end

    it "raises when the requested number of events is not positive" do
      expect { described_class.call(config, staging, context, n_events: 0) }
        .to raise_error(ArgumentError, "Number of events must be positive")
    end
  end
end
