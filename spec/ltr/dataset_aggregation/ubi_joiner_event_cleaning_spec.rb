# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::DatasetBuilder::UbiJoiner do
  let(:context) do
    instance_double(
      Ltr::DatasetAggregation::DatasetBuilder::Context,
      query_id_field: "query_id",
      doc_id_field: "doc_id",
      hit_ids_field: "query_response_hit_ids",
      cascade_actions: %w[view click],
      logger: Logger.new(nil)
    )
  end
  let(:query) do
    {
      "query_id" => "q1",
      "user_query" => "Vitamin C",
      "timestamp" => "2024-01-01",
      "query_attributes" => { "scores" => { "a" => { "bm25_title" => 1.0 } } },
      "query_response_hit_ids" => ["a"],
    }
  end

  def event(action_name)
    { "query_id" => "q1", "action_name" => action_name, "event_attributes" => { "doc_id" => "a" } }
  end

  describe "#call" do
    it "drops events with a nil or blank action_name" do
      joined = described_class.new(context).call([query], [event("view"), event(nil), event("")])

      expect(joined.first["events"]).to eq([{ "action_name" => "view", "doc_id" => "a" }])
    end

    context "when no event has the doc id field" do
      let(:other_events) { [event("view"), event("click")].map { |e| e.merge("event_attributes" => { "item_id" => "a" }) } }

      it "raises an error that names the field and the config key" do
        expect { described_class.new(context).call([query], other_events) }
          .to raise_error(ArgumentError, /doc_id.*dataset_builder\.doc_id_field/m)
      end
    end

    context "when only events of a non-cascade action lack the doc id field" do
      it "drops them without blaming the doc id field" do
        searches = [event("search"), event("search")].map { |e| e.merge("event_attributes" => {}) }

        expect(described_class.new(context).call([query], searches)).to eq([])
      end
    end

    context "when an event belongs to a query that was cleaned away" do
      it "logs how many events were dropped for that reason" do
        logger = instance_double(Logger, info: nil, warn: nil)
        allow(context).to receive(:logger).and_return(logger)
        orphan = event("view").merge("query_id" => "gone")
        lacking = event("view").merge("query_id" => "gone", "event_attributes" => {})

        scroll_orphan = event("scroll").merge("query_id" => "gone")

        described_class.new(context).call([query], [event("view"), orphan, orphan, lacking, scroll_orphan])

        expect(logger).to have_received(:info).with("Dropped 2 event(s) whose query is not in the query set")
      end
    end

    context "when only some events lack the doc id field" do
      it "keeps the others and logs the counts" do
        logger = instance_double(Logger, info: nil, warn: nil)
        allow(context).to receive(:logger).and_return(logger)
        lacking = event("click").merge("event_attributes" => {})

        joined = described_class.new(context).call([query], [event("view"), lacking])

        expect(joined.first["events"]).to eq([{ "action_name" => "view", "doc_id" => "a" }])
        expect(logger).to have_received(:info).with("Event cleaning: 2 -> 1 (1 removed)")
      end
    end
  end
end
