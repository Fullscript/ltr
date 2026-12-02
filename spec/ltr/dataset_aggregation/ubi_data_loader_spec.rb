# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::UbiDataLoader, :opensearch do
  let(:now) { Time.zone.parse("2025-04-30T00:28:00Z") }
  let(:batch_size) { 100 }
  let(:hit_ids_field) { "query_response_hit_ids" }
  let(:query_id_field) { "query_id" }
  let(:conversion_rate_targets) do
    [
      { "name" => "ctr", "numerator" => "view_count", "denominator" => "impression_count", "weight" => 1.0, "nu" => 1.0 },
      { "name" => "cvr", "numerator" => "purchase_count", "denominator" => "view_count", "weight" => 1.0, "nu" => 1.0 },
    ]
  end
  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      hit_ids_field: hit_ids_field,
      query_id_field: query_id_field,
      doc_id_field: "doc_id",
      dataset_builder: { "conversion_rate_targets" => conversion_rate_targets },
      config: { "dataset_builder" => { "conversion_rate_targets" => conversion_rate_targets } },
      ubi_data_loader: {
        "n_events" => 5,
        "batch_size" => batch_size,
        "max_days_ago" => 3,
        "index" => { "queries" => "ubi_queries", "events" => "ubi_events" },
        "opensearch" => {
          "url" => "http://opensearch.example.com",
          "username" => "os_user",
          "password" => "os_pass",
        },
      }
    )
  end
  let(:opensearch_client_double) { instance_double(OpenSearch::Client) }
  let(:mock_events_response) do
    {
      "hits" => {
        "hits" => [
          {
            "_source" => { "query_id" => "q1", "action_name" => "click" },
            "sort" => [1],
          },
          {
            "_source" => { "query_id" => "q2", "action_name" => "view" },
            "sort" => [2],
          },
        ],
      },
    }
  end
  let(:mock_queries_response) do
    {
      "hits" => {
        "hits" => [
          {
            "_source" => { "query_id" => "q1", "user_query" => "test query 1" },
            "sort" => [1, "doc1"],
          },
          {
            "_source" => { "query_id" => "q2", "user_query" => "test query 2" },
            "sort" => [2, "doc2"],
          },
        ],
      },
    }
  end

  before do
    travel_to now
    allow(Ltr.config).to receive(:opensearch_connect_options).and_return({})
    allow(OpenSearch::Client).to receive(:new).and_return(opensearch_client_double)
  end

  after { travel_back }

  describe "the date window" do
    let(:now) { Time.zone.parse("2025-04-30T00:28:00Z") }

    def range_of(opts = {})
      allow(opensearch_client_double).to receive(:search).and_return({ "hits" => { "hits" => [] } })
      described_class.call(config, **opts)
      bounds = nil
      expect(opensearch_client_double).to have_received(:search).with(hash_including(index: "ubi_events")) do |args|
        bounds = args[:body][:query][:bool][:filter].find { |f| f[:range] }[:range][:timestamp]
      end
      bounds
    end

    around do |example|
      original_tz = ENV["TZ"]
      original_zone = Time.zone
      ENV["TZ"] = "Pacific/Honolulu"
      Time.zone = "Pacific/Honolulu"
      example.run
    ensure
      ENV["TZ"] = original_tz
      Time.zone = original_zone
    end

    it "covers the UTC days from max_days_ago before the current UTC date to the current UTC date" do
      expect(range_of).to eq(gte: "2025-04-27T00:00:00Z", lte: "2025-04-30T23:59:59Z")
    end

    it "rejects a Time passed as start_date" do
      expect { described_class.call(config, start_date: Time.utc(2025, 4, 1, 10)) }
        .to raise_error(ArgumentError, /must be Date objects/)
    end

    it "rejects a DateTime passed as start_date or end_date" do
      expect { described_class.call(config, start_date: DateTime.new(2025, 4, 1, 10)) }
        .to raise_error(ArgumentError, /must be Date objects/)
      expect { described_class.call(config, end_date: DateTime.new(2025, 4, 30, 10)) }
        .to raise_error(ArgumentError, /must be Date objects/)
    end

    it "reads today once, so a run that crosses UTC midnight keeps the window width" do
      travel_back
      allow(Time).to receive(:now).and_return(Time.utc(2025, 4, 30, 23, 59, 59), Time.utc(2025, 5, 1, 0, 0, 1))

      expect(range_of).to eq(gte: "2025-04-27T00:00:00Z", lte: "2025-04-30T23:59:59Z")
    end

    it "reads start_date and end_date as UTC dates" do
      bounds = range_of(start_date: Date.new(2025, 4, 1), end_date: Date.new(2025, 4, 2))

      expect(bounds).to eq(gte: "2025-04-01T00:00:00Z", lte: "2025-04-02T23:59:59Z")
    end
  end

  describe "call" do
    context "when called with default parameters" do
      subject(:data) { described_class.call(config) }

      before do
        allow(opensearch_client_double).to receive(:search)
          .with(hash_including(index: "ubi_events"))
          .and_return(mock_events_response, { "hits" => { "hits" => [] } })

        allow(opensearch_client_double).to receive(:search)
          .with(hash_including(index: "ubi_queries"))
          .and_return(mock_queries_response)
      end

      it "returns a hash with queries and events data" do
        expect(data).to have_key(:events)
        expect(data).to have_key(:queries)
        expect(data[:events]).to eq([
          { "query_id" => "q1", "action_name" => "click" },
          { "query_id" => "q2", "action_name" => "view" },
        ])
        expect(data[:queries]).to eq([
          { "query_id" => "q1", "user_query" => "test query 1" },
          { "query_id" => "q2", "user_query" => "test query 2" },
        ])
      end

      it "makes correct OpenSearch queries" do
        expected_events_search = hash_including(
          index: "ubi_events",
          body: hash_including(
            size: 5,
            sort: [{ timestamp: { order: :desc } }, { _doc: { order: :asc } }],
            _source: ["query_id", "action_name", "event_attributes"],
            query: hash_including(
              bool: hash_including(
                filter: array_including(
                  hash_including(
                    range: hash_including(
                      timestamp: hash_including(:gte, :lte)
                    )
                  )
                )
              )
            )
          )
        )

        expected_queries_search = hash_including(
          index: "ubi_queries",
          body: hash_including(
            size: batch_size,
            sort: [{ timestamp: { order: :desc } }, { _doc: { order: :asc } }],
            _source: ["query_id", "user_query", "query_attributes", "timestamp", "query_response_hit_ids"],
            query: hash_including(
              bool: hash_including(
                filter: array_including(
                  hash_including(
                    terms: hash_including(
                      query_id: ["q1", "q2"]
                    )
                  )
                )
              )
            )
          )
        )

        data

        expect(opensearch_client_double).to have_received(:search).with(expected_events_search)
        expect(opensearch_client_double).to have_received(:search).with(expected_queries_search)
      end
    end

    context "when fetching events" do
      before do
        allow(opensearch_client_double).to receive(:search).and_return(mock_events_response, { "hits" => { "hits" => [] } }, mock_queries_response)
      end

      it "asks only for events whose action is a cascade action" do
        described_class.call(config)

        expect(opensearch_client_double).to have_received(:search).with(
          hash_including(index: "ubi_events", body: hash_including(query: hash_including(bool: { filter: array_including({ terms: { action_name: %w[view purchase] } }) })))
        ).at_least(:once)
      end
    end

    context "when dataset_builder.hit_ids_field is overridden" do
      let(:hit_ids_field) { "shown_ids" }

      it "adds the configured hit ids field to the queries _source" do
        allow(opensearch_client_double).to receive(:search).and_return(mock_events_response, mock_queries_response)

        described_class.call(config)

        expect(opensearch_client_double).to have_received(:search)
          .with(hash_including(index: "ubi_queries", body: hash_including(_source: array_including("shown_ids"))))
      end
    end

    context "when dataset_builder.query_id_field is overridden" do
      let(:query_id_field) { "session_id" }
      let(:ubi_config) { build_ubi_config("query_id_field" => query_id_field, "doc_id_field" => config.doc_id_field, "hit_ids_field" => config.hit_ids_field) }
      let(:event) do
        Ltr::Ubi.event(config: ubi_config, query_id: "s1", action_name: "click", doc_id: "prodA", timestamp: now)
      end
      let(:query) do
        Ltr::Ubi.query(config: ubi_config, query_id: "s1", user_query: "vitamin c", timestamp: now,
          scores: { "prodA" => { "bm25_name" => 0.9 } }, hit_ids: ["prodA"])
      end

      before do
        allow(opensearch_client_double).to receive(:search)
          .with(hash_including(index: "ubi_events"))
          .and_return({ "hits" => { "hits" => [{ "_source" => event, "sort" => [1] }] } }, { "hits" => { "hits" => [] } })
        allow(opensearch_client_double).to receive(:search)
          .with(hash_including(index: "ubi_queries"))
          .and_return({ "hits" => { "hits" => [{ "_source" => query, "sort" => [1, "prodA"] }] } })
      end

      it "fetches the queries for the events' ids under the configured field" do
        data = described_class.call(config)

        expect(data[:queries]).to eq([query])
        expect(opensearch_client_double).to have_received(:search)
          .with(hash_including(index: "ubi_queries", body: hash_including(query: { bool: { filter: [{ terms: { session_id: ["s1"] } }] } })))
      end

      it "adds the configured field to the events _source" do
        described_class.call(config)

        expect(opensearch_client_double).to have_received(:search)
          .with(hash_including(index: "ubi_events", body: hash_including(_source: array_including("session_id"))))
          .at_least(:once)
      end

      it "adds the configured field to the queries _source" do
        described_class.call(config)

        expect(opensearch_client_double).to have_received(:search)
          .with(hash_including(index: "ubi_queries", body: hash_including(_source: array_including("session_id"))))
      end
    end

    context "when the requested size exceeds batch_size" do
      let(:first_events_batch_response) do
        {
          "hits" => {
            "hits" => [
              { "_source" => { "query_id" => "batch1_q1", "action_name" => "click" }, "sort" => [1] },
              { "_source" => { "query_id" => "batch1_q2", "action_name" => "view" }, "sort" => [2] },
            ],
          },
        }
      end

      let(:second_events_batch_response) do
        {
          "hits" => {
            "hits" => [
              { "_source" => { "query_id" => "batch2_q1", "action_name" => "click" }, "sort" => [3] },
              { "_source" => { "query_id" => "batch2_q2", "action_name" => "view" }, "sort" => [4] },
            ],
          },
        }
      end

      let(:queries_response) do
        {
          "hits" => {
            "hits" => [
              { "_source" => { "query_id" => "batch1_q1", "user_query" => "first batch query 1" } },
              { "_source" => { "query_id" => "batch1_q2", "user_query" => "first batch query 2" } },
              { "_source" => { "query_id" => "batch2_q1", "user_query" => "second batch query 1" } },
              { "_source" => { "query_id" => "batch2_q2", "user_query" => "second batch query 2" } },
            ],
          },
        }
      end

      before do
        allow(opensearch_client_double).to receive(:search)
          .with(hash_including(index: "ubi_events"))
          .and_return(
            first_events_batch_response,
            second_events_batch_response,
            { "hits" => { "hits" => [] } }
          )

        allow(opensearch_client_double).to receive(:search)
          .with(hash_including(index: "ubi_queries"))
          .and_return(queries_response)
      end

      it "combines all pages of events and loads corresponding queries" do
        batch_size = config.ubi_data_loader["batch_size"]
        requested_size = batch_size + 1

        result = described_class.call(config, n_events: requested_size)
        expect(result[:events].pluck("query_id"))
          .to eq(%w[batch1_q1 batch1_q2 batch2_q1 batch2_q2])
        expect(result[:queries].pluck("query_id"))
          .to eq(%w[batch1_q1 batch1_q2 batch2_q1 batch2_q2])
      end

      it "sends the correct sizes and uses search_after for pagination" do
        batch_size = config.ubi_data_loader["batch_size"]
        requested_size = batch_size + 2
        search_calls = []

        allow(opensearch_client_double).to receive(:search) do |args|
          search_calls << args
          if args[:index] == "ubi_events"
            events_call_count = search_calls.count { |call| call[:index] == "ubi_events" }
            case events_call_count
            when 1 then first_events_batch_response
            when 2 then second_events_batch_response
            else { "hits" => { "hits" => [] } }
            end
          else
            queries_response
          end
        end

        described_class.call(config, n_events: requested_size)

        events_calls = search_calls.select { |call| call[:index] == "ubi_events" }
        expect(events_calls.length).to eq(3)

        first_call = events_calls[0]
        expect(first_call[:body][:size]).to eq(batch_size)
        expect(first_call[:body]).not_to have_key(:search_after)

        second_call = events_calls[1]
        first_batch_last_sort = first_events_batch_response.dig("hits", "hits").last["sort"]
        expect(second_call[:body][:size]).to eq(batch_size)
        expect(second_call[:body][:search_after]).to eq(first_batch_last_sort)

        third_call = events_calls[2]
        second_batch_last_sort = second_events_batch_response.dig("hits", "hits").last["sort"]
        expected_remaining_size_third = requested_size - 4
        expect(third_call[:body][:size]).to eq(expected_remaining_size_third)
        expect(third_call[:body][:search_after]).to eq(second_batch_last_sort)

        queries_calls = search_calls.select { |call| call[:index] == "ubi_queries" }
        expect(queries_calls.length).to eq(1)
        queries_call = queries_calls[0]
        expect(queries_call[:body][:size]).to eq(batch_size)
        expect(queries_call[:body][:query][:bool][:filter]).to include(
          hash_including(terms: hash_including(query_id: %w[batch1_q1 batch1_q2 batch2_q1 batch2_q2]))
        )
      end
    end

    context "when query_ids have more than one record" do
      let(:batch_size) { 3 }
      let(:query_ids) { %w[q1 q2 q3] }
      let(:records) do
        [["q3", 94], ["q1", 96], ["q2", 95], ["q1", 97], ["q2", 98], ["q2", 99], ["q1", 100]].map do |query_id, timestamp|
          { "query_id" => query_id, "timestamp" => timestamp }
        end
      end
      let(:queries_calls) { [] }

      def stub_searches(events:, queries:)
        allow(opensearch_client_double).to receive(:search) do |args|
          if args[:index] == "ubi_events"
            events_page(events, args[:body])
          else
            queries_calls << args[:body]
            queries_page(queries, args[:body])
          end
        end
      end

      def events_page(events, body)
        remaining = body[:search_after] ? events.drop(body[:search_after].first) : events
        hits = remaining.first(body[:size]).each_with_index.map do |event, index|
          { "_source" => event, "sort" => [(body[:search_after]&.first || 0) + index + 1] }
        end
        { "hits" => { "hits" => hits } }
      end

      def queries_page(queries, body)
        wanted = body.dig(:query, :bool, :filter).find { |clause| clause[:terms] }[:terms][:query_id]
        hits = queries.each_with_index
          .filter_map { |query, doc| { "_source" => query, "sort" => sort_values(query, doc, body[:sort]) } if wanted.include?(query["query_id"]) }
          .sort_by { |hit| hit["sort"] }
          .select { |hit| body[:search_after].nil? || (hit["sort"] <=> body[:search_after]) == 1 }
          .first(body[:size])
        { "hits" => { "hits" => hits } }
      end

      def sort_values(query, doc, sort)
        values = Array(sort).map do |clause|
          field, options = clause.first
          value = (field == :_doc) ? doc : query[field.to_s].to_i
          (options[:order] == :desc) ? -value : value
        end
        values + [doc]
      end

      def load_queries(events:)
        stub_searches(events: events, queries: records)
        described_class.call(config, n_events: 100)[:queries]
      end

      def events_for(ids)
        ids.map { |query_id| { "query_id" => query_id, "action_name" => "click" } }
      end

      it "loads every record when no query_id repeats" do
        unique = [{ "query_id" => "q1" }, { "query_id" => "q2" }, { "query_id" => "q3" }]
        stub_searches(events: events_for(query_ids), queries: unique)

        expect(described_class.call(config, n_events: 100)[:queries].pluck("query_id")).to eq(query_ids)
      end

      it "loads every record when one query_id has two records" do
        stub_searches(events: events_for(query_ids), queries: [{ "query_id" => "q1" }, { "query_id" => "q1" }, { "query_id" => "q2" }, { "query_id" => "q3" }])

        expect(described_class.call(config, n_events: 100)[:queries].pluck("query_id")).to eq(%w[q1 q1 q2 q3])
      end

      it "loads every record of every query_id, newest first, when the matches span pages" do
        queries = load_queries(events: events_for(query_ids))

        expect(queries_calls.length).to eq(3)
        expect(queries.pluck("query_id").tally).to eq("q1" => 3, "q2" => 3, "q3" => 1)
        expect(queries.select { |query| query["query_id"] == "q1" }.pluck("timestamp")).to eq([100, 97, 96])
      end
    end

    context "when events tie on the timestamp across a page boundary" do
      let(:batch_size) { 2 }
      let(:tied_events) do
        (1..4).map do |number|
          { "query_id" => "q#{number}", "action_name" => "click", "timestamp" => "t", "_doc" => number }
        end
      end

      def tie_sensitive_page(body)
        sort_keys = body[:sort].map { |clause| clause.keys.first.to_s }
        after = body[:search_after]
        hits = tied_events
          .map { |document|
            { "_source" => document.slice(*body[:_source]), "sort" => sort_keys.map { |key| document[key] } }
          }
          .select { |hit| after.nil? || (hit["sort"] <=> after) == 1 }
          .first(body[:size])

        { "hits" => { "hits" => hits } }
      end

      before do
        allow(opensearch_client_double).to receive(:search) do |args|
          (args[:index] == "ubi_events") ? tie_sensitive_page(args[:body]) : { "hits" => { "hits" => [] } }
        end
      end

      it "loads every tied event" do
        result = described_class.call(config, n_events: 4)

        expect(result[:events].pluck("query_id")).to eq(%w[q1 q2 q3 q4])
      end
    end

    context "when there is no data to page through" do
      let(:requested_size) { config.ubi_data_loader["batch_size"] + 1 }
      let(:empty_response) { { "hits" => { "hits" => [] } } }

      before do
        allow(opensearch_client_double).to receive(:search)
          .with(hash_including(index: "ubi_queries"))
          .and_return(empty_response)

        allow(opensearch_client_double).to receive(:search)
          .with(hash_including(index: "ubi_events"))
          .and_return(empty_response)
      end

      it "returns no results and only calls events index" do
        result = described_class.call(config, n_events: requested_size)

        expect(result[:queries]).to be_empty
        expect(result[:events]).to be_empty

        expect(opensearch_client_double)
          .to have_received(:search)
          .with(hash_including(index: "ubi_events"))
          .once

        expect(opensearch_client_double)
          .not_to have_received(:search)
          .with(hash_including(index: "ubi_queries"))
      end
    end

    context "when called with custom parameters" do
      before do
        allow(opensearch_client_double).to receive(:search)
          .with(hash_including(index: "ubi_events"))
          .and_return(mock_events_response, { "hits" => { "hits" => [] } })

        allow(opensearch_client_double).to receive(:search)
          .with(hash_including(index: "ubi_queries"))
          .and_return(mock_queries_response)
      end

      it "uses the provided parameters in the search queries" do
        expected_date_range = {
          range: {
            timestamp: {
              gte: "2025-04-23T00:00:00Z",
              lte: "2025-04-29T23:59:59Z",
            },
          },
        }

        expected_events_search = hash_including(
          index: "ubi_events",
          body: hash_including(
            size: 10,
            query: hash_including(
              bool: hash_including(
                filter: array_including(expected_date_range, { term: { query_id: "456" } })
              )
            )
          )
        )

        expected_queries_search = hash_including(
          index: "ubi_queries",
          body: hash_including(
            size: batch_size,
            query: hash_including(
              bool: hash_including(
                filter: array_including(
                  { term: { query_id: "123" } },
                  hash_including(terms: hash_including(query_id: ["q1", "q2"]))
                )
              )
            )
          )
        )

        described_class.call(
          config,
          start_date: Date.new(2025, 4, 23),
          end_date: Date.new(2025, 4, 29),
          n_events: 10,
          custom_events_filters: [{ term: { query_id: "456" } }],
          custom_queries_filters: [{ term: { query_id: "123" } }]
        )

        expect(opensearch_client_double).to have_received(:search).with(expected_events_search)
        expect(opensearch_client_double).to have_received(:search).with(expected_queries_search)
      end
    end

    context "when config has custom_filters" do
      let(:custom_filters_yaml_content) do
        {
          "queries" => [{ "term" => { "application" => "web_application" } }],
          "events" => [{ "term" => { "user_role" => "staff" } }],
        }
      end

      let(:config_with_custom_filters) do
        config_object = OpenStruct.new
        ubi_data_loader_config = {
          "n_events" => 5,
          "batch_size" => 100,
          "max_days_ago" => 3,
          "index" => { "queries" => "ubi_queries", "events" => "ubi_events" },
          "opensearch" => {
            "url" => "OPENSEARCH_URL",
            "username" => "OPENSEARCH_USERNAME",
            "password" => "OPENSEARCH_PASSWORD",
          },
        }
        config_object.ubi_data_loader = ubi_data_loader_config
        config_object.hit_ids_field = "query_response_hit_ids"
        config_object.query_id_field = "query_id"
        config_object.dataset_builder = { "conversion_rate_targets" => conversion_rate_targets }
        config_object.config = { "dataset_builder" => config_object.dataset_builder }
        config_object.custom_filters = "/path/to/custom_filters.yml"
        allow(YAML).to receive(:load_file).with("/path/to/custom_filters.yml").and_return(custom_filters_yaml_content)

        config_object
      end

      before do
        allow(opensearch_client_double).to receive(:search)
          .with(hash_including(index: "ubi_events"))
          .and_return(mock_events_response, { "hits" => { "hits" => [] } })

        allow(opensearch_client_double).to receive(:search)
          .with(hash_including(index: "ubi_queries"))
          .and_return(mock_queries_response)
      end

      it "uses custom filters from config when no custom filters are explicitly provided" do
        expected_events_search = hash_including(
          index: "ubi_events",
          body: hash_including(
            query: hash_including(
              bool: hash_including(
                filter: array_including(
                  { "term" => { "user_role" => "staff" } }
                )
              )
            )
          )
        )

        expected_queries_search = hash_including(
          index: "ubi_queries",
          body: hash_including(
            query: hash_including(
              bool: hash_including(
                filter: array_including(
                  { "term" => { "application" => "web_application" } }
                )
              )
            )
          )
        )

        described_class.call(config_with_custom_filters)

        expect(opensearch_client_double).to have_received(:search).with(expected_events_search).at_least(1).times
        expect(opensearch_client_double).to have_received(:search).with(expected_queries_search).once
      end

      it "overrides config custom filters when explicit custom filters are provided" do
        expected_events_search = hash_including(
          index: "ubi_events",
          body: hash_including(
            query: hash_including(
              bool: hash_including(
                filter: array_including(
                  { term: { user_role: "customer" } }
                )
              )
            )
          )
        )

        expected_queries_search = hash_including(
          index: "ubi_queries",
          body: hash_including(
            query: hash_including(
              bool: hash_including(
                filter: array_including(
                  { term: { application: "mobile_application" } }
                )
              )
            )
          )
        )

        described_class.call(
          config_with_custom_filters,
          custom_events_filters: [{ term: { user_role: "customer" } }],
          custom_queries_filters: [{ term: { application: "mobile_application" } }]
        )

        expect(opensearch_client_double).to have_received(:search).with(expected_events_search).at_least(1).times
        expect(opensearch_client_double).to have_received(:search).with(expected_queries_search).once
      end
    end

    context "when validation fails" do
      it "raises when the rate targets give no cascade actions" do
        allow(config).to receive(:config).and_return({ "dataset_builder" => { "conversion_rate_targets" => [] } })

        expect { described_class.call(config) }.to raise_error(Ltr::ConfigurationError, /conversion_rate_targets must be a non-empty array/)
      end

      it "raises when dataset_builder has no conversion_rate_targets" do
        allow(config).to receive(:config).and_return({})

        expect { described_class.call(config) }.to raise_error(Ltr::ConfigurationError, /conversion_rate_targets must be a non-empty array/)
      end

      it "raises before any OpenSearch call when a conversion feature names an action no rate target names" do
        allow(config).to receive(:config).and_return(
          "dataset_builder" => {
            "conversion_rate_targets" => conversion_rate_targets,
            "conversion_features" => [{ "name" => "cart_rate", "numerator" => "add_to_cart_count", "denominator" => "view_count" }],
          }
        )

        allow(opensearch_client_double).to receive(:search)

        expect { described_class.call(config) }.to raise_error(Ltr::ConfigurationError, /conversion_features 'cart_rate'/)
        expect(opensearch_client_double).not_to have_received(:search)
      end

      it "raises error when start_date is after end_date" do
        expect do
          described_class.call(config, start_date: now.to_date, end_date: now.to_date - 1)
        end.to raise_error(ArgumentError, /Start date cannot be after end date/)
      end

      it "raises error when n_events is not positive" do
        expect do
          described_class.call(config, n_events: 0)
        end.to raise_error(ArgumentError, /Number of events must be positive/)
      end

      it "raises error when custom_queries_filters is not an array" do
        expect do
          described_class.call(config, custom_queries_filters: "not array")
        end.to raise_error(ArgumentError, /Custom queries filters must be an array/)
      end

      it "raises error when custom_events_filters is not an array" do
        expect do
          described_class.call(config, custom_events_filters: "nope")
        end.to raise_error(ArgumentError, /Custom events filters must be an array/)
      end
    end

    context "when OpenSearch URL is missing" do
      let(:config) do
        instance_double(
          Ltr::ConfigLoader,
          query_id_field: "query_id",
          dataset_builder: { "conversion_rate_targets" => conversion_rate_targets },
          config: { "dataset_builder" => { "conversion_rate_targets" => conversion_rate_targets } },
          ubi_data_loader: {
            "n_events" => 5,
            "batch_size" => 100,
            "max_days_ago" => 3,
            "index" => { "queries" => "ubi_queries", "events" => "ubi_events" },
            "opensearch" => {
              "url" => nil,
              "username" => "os_user",
              "password" => "os_pass",
            },
          }
        )
      end

      it "raises an error" do
        expect do
          described_class.call(config)
        end.to raise_error(ArgumentError, /OpenSearch URL is required/)
      end
    end

    context "when OpenSearch raises retryable errors" do
      it "retries and eventually succeeds" do
        stub_const("Ltr::DatasetAggregation::UbiDataLoaderBase::MAX_RETRIES", 3)

        call_count = 0
        allow(opensearch_client_double).to receive(:search) do |args|
          call_count += 1 if args[:index] == "ubi_events"
          if call_count <= 2 && args[:index] == "ubi_events"
            raise Faraday::ConnectionFailed.new("Connection failed")
          elsif args[:index] == "ubi_events"
            mock_events_response
          else
            mock_queries_response
          end
        end

        loader = described_class.new(config)
        allow(loader).to receive(:sleep)

        data = loader.call
        expect(data).to have_key(:events)
        expect(data).to have_key(:queries)
        expect(loader).to have_received(:sleep).with(10).ordered
        expect(loader).to have_received(:sleep).with(20).ordered
        expect(loader).to have_received(:sleep).twice
      end

      it "raises error after max retries" do
        allow(opensearch_client_double).to receive(:search).and_raise(Faraday::ConnectionFailed.new("Connection failed"))
        stub_const("Ltr::DatasetAggregation::UbiDataLoaderBase::MAX_RETRIES", 2)

        loader = described_class.new(config)
        allow(loader).to receive(:sleep)

        expect { loader.call }.to raise_error(Faraday::ConnectionFailed, /Connection failed/)
        expect(opensearch_client_double).to have_received(:search).twice
        expect(loader).to have_received(:sleep).once.with(10)
      end

      it "raises a client error at once without retrying" do
        allow(opensearch_client_double).to receive(:search)
          .and_raise(OpenSearch::Transport::Transport::Errors::NotFound.new("[404] index_not_found"))

        loader = described_class.new(config)
        allow(loader).to receive(:sleep)

        expect { loader.call }.to raise_error(OpenSearch::Transport::Transport::Errors::NotFound)
        expect(opensearch_client_double).to have_received(:search).once
        expect(loader).not_to have_received(:sleep)
      end

      it "raises a client error the gem does not map at once without retrying" do
        allow(opensearch_client_double).to receive(:search)
          .and_raise(OpenSearch::Transport::Transport::ServerError.new("[422] unprocessable"))

        loader = described_class.new(config)
        allow(loader).to receive(:sleep)

        expect { loader.call }.to raise_error(OpenSearch::Transport::Transport::ServerError)
        expect(opensearch_client_double).to have_received(:search).once
      end

      it "retries a 5xx the gem does not map" do
        allow(opensearch_client_double).to receive(:search)
          .and_raise(OpenSearch::Transport::Transport::ServerError.new("[507] insufficient storage"))
        stub_const("Ltr::DatasetAggregation::UbiDataLoaderBase::MAX_RETRIES", 2)

        loader = described_class.new(config)
        allow(loader).to receive(:sleep)

        expect { loader.call }.to raise_error(OpenSearch::Transport::Transport::ServerError)
        expect(opensearch_client_double).to have_received(:search).twice
      end

      { "TooManyRequests" => 429, "RequestTimeout" => 408 }.each do |error_name, status|
        it "retries a #{error_name} and then raises it" do
          error_class = OpenSearch::Transport::Transport::Errors.const_get(error_name)
          allow(opensearch_client_double).to receive(:search).and_raise(error_class.new("[#{status}] slow down"))
          stub_const("Ltr::DatasetAggregation::UbiDataLoaderBase::MAX_RETRIES", 2)

          loader = described_class.new(config)
          allow(loader).to receive(:sleep)

          expect { loader.call }.to raise_error(error_class)
          expect(opensearch_client_double).to have_received(:search).twice
        end
      end

      it "retries a 503 and then raises it" do
        allow(opensearch_client_double).to receive(:search)
          .and_raise(OpenSearch::Transport::Transport::Errors::ServiceUnavailable.new("[503] busy"))
        stub_const("Ltr::DatasetAggregation::UbiDataLoaderBase::MAX_RETRIES", 2)

        loader = described_class.new(config)
        allow(loader).to receive(:sleep)

        expect { loader.call }.to raise_error(OpenSearch::Transport::Transport::Errors::ServiceUnavailable)
        expect(opensearch_client_double).to have_received(:search).twice
      end
    end
  end
end
