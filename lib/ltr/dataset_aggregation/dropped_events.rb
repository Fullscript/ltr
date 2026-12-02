# frozen_string_literal: true

module Ltr::DatasetAggregation::DroppedEvents
  class << self
    # Returns the event's `event_attributes.<doc_id_field>` value, or nil when it is blank.
    def doc_id(event, doc_id_field)
      event.dig("event_attributes", doc_id_field).presence
    end

    # Returns true when the event has no `event_attributes.<doc_id_field>` value.
    def doc_id_missing?(event, doc_id_field)
      doc_id(event, doc_id_field).nil?
    end

    # Logs how many events were dropped because their query is not in the query set, for example when a custom query filter removed the query. Logs nothing for zero.
    def report_orphan_events(logger, count)
      logger.info("Dropped #{count} event(s) whose query is not in the query set") if count.positive?
    end

    # Raises `ArgumentError` when `total` events came in and all of them lack the document ID, which means `doc_id_field` is wrong.
    def report_missing_doc_id(total, without_doc_id, doc_id_field)
      return if total.zero? || without_doc_id < total

      raise ArgumentError,
        "None of the #{total} events has `event_attributes.#{doc_id_field}`. " \
        "If your events store the document id under another field, set `dataset_builder.doc_id_field`."
    end
  end
end
