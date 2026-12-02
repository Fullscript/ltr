# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Ubi do
  let(:config) { build_ubi_config }

  describe ".query" do
    let(:base_args) do
      {
        config: config,
        query_id: "q1",
        user_query: "vitamin c",
        timestamp: Time.utc(2025, 4, 30, 0, 28, 0),
        scores: { "prodA" => { "bm25_name" => 0.90 }, "prodB" => { "bm25_name" => 0.70 } },
        hit_ids: ["prodA", "prodB"],
      }
    end

    it "builds a ubi_queries-shaped hash from required args only" do
      result = described_class.query(**base_args)

      expect(result).to eq(
        "query_id" => "q1",
        "user_query" => "vitamin c",
        "timestamp" => "2025-04-30T00:28:00Z",
        "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.90 }, "prodB" => { "bm25_name" => 0.70 } } },
        "query_response_hit_ids" => ["prodA", "prodB"]
      )
    end

    it "leaves the caller's Time in its own zone" do
      local_time = Time.new(2025, 4, 30, 9, 28, 0, "+09:00")

      result = described_class.query(**base_args, timestamp: local_time)

      expect(result["timestamp"]).to eq("2025-04-30T00:28:00Z")
      expect(local_time.utc?).to be(false)
      expect(local_time.utc_offset).to eq(9 * 3600)
    end

    it "includes optional keys when given" do
      result = described_class.query(**base_args, application: "web_application", client_id: "c1", query_response_id: "r1")

      expect(result).to include(
        "application" => "web_application",
        "client_id" => "c1",
        "query_response_id" => "r1"
      )
    end

    it "preserves scores hash key order" do
      scores = { "prodB" => { "bm25_name" => 0.70 }, "prodA" => { "bm25_name" => 0.90 } }
      result = described_class.query(**base_args, scores: scores)

      expect(result.dig("query_attributes", "scores").keys).to eq(["prodB", "prodA"])
    end

    it "accepts a Date timestamp and emits UTC ISO8601" do
      result = described_class.query(**base_args, timestamp: Date.new(2025, 4, 30))
      expect(result["timestamp"]).to eq("2025-04-30T00:00:00Z")
    end

    it "accepts an ActiveSupport::TimeWithZone timestamp and emits UTC ISO8601" do
      result = described_class.query(**base_args, timestamp: Time.zone.parse("2025-04-30 00:28:00"))
      expect(result["timestamp"]).to eq("2025-04-30T00:28:00Z")
    end

    it "accepts a valid ISO8601 string timestamp" do
      result = described_class.query(**base_args, timestamp: "2025-04-30T00:28:00Z")
      expect(result["timestamp"]).to eq("2025-04-30T00:28:00Z")
    end

    it "normalizes a non-UTC-offset ISO8601 string timestamp to UTC" do
      result = described_class.query(**base_args, timestamp: "2025-04-30T05:28:00+05:00")
      expect(result["timestamp"]).to eq("2025-04-30T00:28:00Z")
    end

    it "uses the configured query_id_field as the output key when overridden" do
      result = described_class.query(**base_args, config: build_ubi_config("query_id_field" => "qid"))

      expect(result).to have_key("qid")
      expect(result).not_to have_key("query_id")
    end

    it "writes hit ids under the configured hit_ids_field when overridden" do
      result = described_class.query(**base_args, config: build_ubi_config("hit_ids_field" => "shown_ids"))

      expect(result["shown_ids"]).to eq(["prodA", "prodB"])
      expect(result).not_to have_key("query_response_hit_ids")
    end

    it "requires config" do
      expect { described_class.query(**base_args.except(:config)) }.to raise_error(ArgumentError, /missing keyword: :config/)
    end

    it "rejects a config that is not a Ltr::ConfigLoader" do
      expect { described_class.query(**base_args, config: { "query_id_field" => "qid" }) }
        .to raise_error(ArgumentError, /Config must be a Ltr::ConfigLoader/)
    end

    it "rejects a missing query_id" do
      expect { described_class.query(**base_args, query_id: nil) }.to raise_error(ArgumentError, /Query id must be/)
    end

    it "rejects a non-string query_id" do
      expect { described_class.query(**base_args, query_id: 1) }.to raise_error(ArgumentError, /Query id must be/)
    end

    it "rejects a blank user_query" do
      expect { described_class.query(**base_args, user_query: "") }.to raise_error(ArgumentError, /User query must be/)
    end

    it "rejects a nil timestamp" do
      expect { described_class.query(**base_args, timestamp: nil) }.to raise_error(ArgumentError, /Timestamp is required/)
    end

    it "rejects a malformed ISO8601 string timestamp" do
      expect { described_class.query(**base_args, timestamp: "not-a-date") }.to raise_error(ArgumentError, /Timestamp string must be valid ISO8601/)
    end

    it "rejects an unsupported timestamp type" do
      expect { described_class.query(**base_args, timestamp: 12345) }.to raise_error(ArgumentError, /Timestamp must be a Time, Date, or ISO8601 string/)
    end

    it "rejects scores that are not a hash" do
      expect { described_class.query(**base_args, scores: []) }.to raise_error(ArgumentError, /Scores must be a non-empty hash/)
    end

    it "rejects an empty scores hash" do
      expect { described_class.query(**base_args, scores: {}) }.to raise_error(ArgumentError, /Scores must be a non-empty hash/)
    end

    it "rejects a scores entry whose value is not a hash" do
      expect { described_class.query(**base_args, scores: { "prodA" => 0.9 }) }.to raise_error(ArgumentError, /Each scores entry must be a hash/)
    end

    it "rejects missing hit_ids" do
      expect { described_class.query(**base_args.except(:hit_ids)) }.to raise_error(ArgumentError, /missing keyword: :hit_ids/)
    end

    it "rejects hit_ids that are not an array" do
      expect { described_class.query(**base_args, hit_ids: "prodA") }.to raise_error(ArgumentError, /Hit ids must be a non-empty array/)
    end

    it "rejects an empty hit_ids array" do
      expect { described_class.query(**base_args, hit_ids: []) }.to raise_error(ArgumentError, /Hit ids must be a non-empty array/)
    end

    it "rejects a non-string application" do
      expect { described_class.query(**base_args, application: 1) }.to raise_error(ArgumentError, /Application must be a string/)
    end

    it "rejects a non-string client_id" do
      expect { described_class.query(**base_args, client_id: 1) }.to raise_error(ArgumentError, /Client id must be a string/)
    end

    it "rejects a non-string query_response_id" do
      expect { described_class.query(**base_args, query_response_id: 1) }.to raise_error(ArgumentError, /Query response id must be a string/)
    end
  end

  describe ".event" do
    let(:base_args) do
      {
        config: config,
        query_id: "q1",
        action_name: "view",
        doc_id: "prodA",
        timestamp: Time.utc(2025, 4, 30, 0, 28, 0),
      }
    end

    it "builds a ubi_events-shaped hash with doc_id nested under event_attributes" do
      result = described_class.event(**base_args)

      expect(result).to eq(
        "query_id" => "q1",
        "action_name" => "view",
        "event_attributes" => { "doc_id" => "prodA" },
        "timestamp" => "2025-04-30T00:28:00Z"
      )
    end

    it "nests doc_id under the configured doc_id_field when overridden" do
      result = described_class.event(**base_args, config: build_ubi_config("doc_id_field" => "sku"))

      expect(result["event_attributes"]).to eq("sku" => "prodA")
    end

    it "uses the configured query_id_field as the output key when overridden" do
      result = described_class.event(**base_args, config: build_ubi_config("query_id_field" => "qid"))

      expect(result).to have_key("qid")
      expect(result).not_to have_key("query_id")
    end

    it "accepts a Date timestamp and emits UTC ISO8601" do
      result = described_class.event(**base_args, timestamp: Date.new(2025, 4, 30))
      expect(result["timestamp"]).to eq("2025-04-30T00:00:00Z")
    end

    it "normalizes a non-UTC-offset ISO8601 string timestamp to UTC" do
      result = described_class.event(**base_args, timestamp: "2025-04-30T05:28:00+05:00")
      expect(result["timestamp"]).to eq("2025-04-30T00:28:00Z")
    end

    it "requires config" do
      expect { described_class.event(**base_args.except(:config)) }.to raise_error(ArgumentError, /missing keyword: :config/)
    end

    it "rejects a config that is not a Ltr::ConfigLoader" do
      expect { described_class.event(**base_args, config: nil) }
        .to raise_error(ArgumentError, /Config must be a Ltr::ConfigLoader/)
    end

    it "rejects a missing query_id" do
      expect { described_class.event(**base_args, query_id: nil) }.to raise_error(ArgumentError, /Query id must be/)
    end

    it "rejects a blank action_name" do
      expect { described_class.event(**base_args, action_name: "") }.to raise_error(ArgumentError, /Action name must be/)
    end

    it "rejects a blank doc_id" do
      expect { described_class.event(**base_args, doc_id: "") }.to raise_error(ArgumentError, /Doc id must be/)
    end

    it "rejects a nil timestamp" do
      expect { described_class.event(**base_args, timestamp: nil) }.to raise_error(ArgumentError, /Timestamp is required/)
    end
  end

  describe "with a real config loader" do
    let(:timestamp) { Time.utc(2025, 4, 30, 0, 28, 0) }
    let(:catalog_loader) do
      build_ubi_config("query_id_field" => "search_id", "doc_id_field" => "item_id", "hit_ids_field" => "shown_item_ids")
    end
    let(:typeahead_loader) do
      build_ubi_config("query_id_field" => "typeahead_id", "doc_id_field" => "ml_id", "hit_ids_field" => "ml_ids")
    end

    it "builds a query with the loader's query id and hit ids field names" do
      result = described_class.query(
        config: catalog_loader, query_id: "q1", user_query: "vitamin c", timestamp: timestamp,
        scores: { "prodA" => { "bm25_name" => 0.9 } }, hit_ids: ["prodA"]
      )

      expect(result).to include("search_id" => "q1", "shown_item_ids" => ["prodA"])
      expect(result.keys).not_to include("query_id", "query_response_hit_ids")
    end

    it "builds an event with the loader's query id and doc id field names" do
      result = described_class.event(config: catalog_loader, query_id: "q1", action_name: "view", doc_id: "prodA", timestamp: timestamp)

      expect(result).to include("search_id" => "q1", "event_attributes" => { "item_id" => "prodA" })
    end

    it "writes each model's own field names when two loaders are used in one process" do
      catalog = described_class.event(config: catalog_loader, query_id: "q1", action_name: "view", doc_id: "prodA", timestamp: timestamp)
      typeahead = described_class.event(config: typeahead_loader, query_id: "q2", action_name: "view", doc_id: "mlA", timestamp: timestamp)

      expect(catalog).to include("search_id" => "q1", "event_attributes" => { "item_id" => "prodA" })
      expect(typeahead).to include("typeahead_id" => "q2", "event_attributes" => { "ml_id" => "mlA" })
    end
  end

  describe "round-trip with UbiJoiner" do
    it "survives clean_events and joins correctly when doc_id_field is overridden away from the default" do
      config = build_ubi_config("query_id_field" => "query_id", "doc_id_field" => "sku")

      query_hash = described_class.query(
        config: config,
        query_id: "q1",
        user_query: "vitamin c",
        timestamp: Time.utc(2025, 4, 30, 0, 28, 0),
        scores: { "prodA" => { "bm25_name" => 0.90 } },
        hit_ids: ["prodA"]
      )
      event_hash = described_class.event(
        config: config,
        query_id: "q1",
        action_name: "view",
        doc_id: "prodA",
        timestamp: Time.utc(2025, 4, 30, 0, 28, 0)
      )

      context = Ltr::DatasetAggregation::DatasetBuilder::Context.build(config)

      joined = Ltr::DatasetAggregation::DatasetBuilder::UbiJoiner.new(context).call([query_hash], [event_hash])

      expect(joined.length).to eq(1)
      expect(joined.first["events"]).to eq([{ "action_name" => "view", "sku" => "prodA" }])
    end
  end
end
