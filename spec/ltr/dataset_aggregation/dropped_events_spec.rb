# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::DroppedEvents do
  describe ".report_missing_doc_id" do
    it "raises an ArgumentError that names the field and the config key when every event lacks the doc id" do
      expect { described_class.report_missing_doc_id(2, 2, "product_id") }
        .to raise_error(ArgumentError, "None of the 2 events has `event_attributes.product_id`. If your events store the document id under another field, set `dataset_builder.doc_id_field`.")
    end

    it "does not raise when some events have the doc id" do
      expect { described_class.report_missing_doc_id(2, 1, "product_id") }.not_to raise_error
    end

    it "does not raise when no event came in" do
      expect { described_class.report_missing_doc_id(0, 0, "product_id") }.not_to raise_error
    end
  end

  describe ".report_orphan_events" do
    it "logs the count of events whose query is not in the query set" do
      logger = instance_double(Logger, info: nil)

      described_class.report_orphan_events(logger, 3)

      expect(logger).to have_received(:info).with("Dropped 3 event(s) whose query is not in the query set")
    end

    it "logs nothing when no event is an orphan" do
      logger = instance_double(Logger, info: nil)

      described_class.report_orphan_events(logger, 0)

      expect(logger).not_to have_received(:info)
    end
  end

  describe ".doc_id" do
    it "returns the value of the doc id field" do
      expect(described_class.doc_id({ "event_attributes" => { "product_id" => 7 } }, "product_id")).to eq(7)
    end

    it "returns nil when the doc id field is absent, blank or the event has no attributes" do
      events = [{ "event_attributes" => { "item_id" => "a" } }, { "event_attributes" => { "product_id" => "" } }, {}]

      expect(events.map { |event| described_class.doc_id(event, "product_id") }).to eq([nil, nil, nil])
    end
  end

  describe ".doc_id_missing?" do
    it "is false when the event has the doc id field" do
      expect(described_class.doc_id_missing?({ "event_attributes" => { "product_id" => "a" } }, "product_id")).to be(false)
    end

    it "is true when the doc id field is absent, blank or the event has no attributes" do
      events = [{ "event_attributes" => { "item_id" => "a" } }, { "event_attributes" => { "product_id" => "" } }, {}]

      expect(events.map { |event| described_class.doc_id_missing?(event, "product_id") }).to eq([true, true, true])
    end
  end
end
