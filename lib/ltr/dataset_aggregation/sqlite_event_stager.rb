# frozen_string_literal: true

# Fetches UBI events in batches and stages them in the SQLite database.

class Ltr::DatasetAggregation::SqliteEventStager
  def initialize(staging:, context:, batch_size:, n_events:, logger:, fetch:)
    @staging = staging
    @context = context
    @batch_size = batch_size
    @n_events = n_events
    @logger = logger
    @fetch = fetch
  end

  # Fetches events in batches until it has fetched `n_events` of them or there are no more.
  # Stages the events that have a query ID and a document ID.
  # Returns `[staged_row_count, query_ids]`, where `query_ids` is a set of the query IDs of the staged events.
  def stage_events
    query_ids = Set.new
    total_rows = 0
    total_hits = 0
    without_doc_id = 0
    search_after = nil
    remaining = n_events
    batch_number = 0
    insert = db.prepare("INSERT INTO staged_events (query_id, doc_id, action_name) VALUES (?, ?, ?)")

    while remaining > 0
      batch_number += 1
      current_batch_size = [remaining, batch_size].min
      logger.info("Events batch #{batch_number}: requesting #{current_batch_size}, #{remaining} remaining")

      hits, search_after = fetch.call(current_batch_size, search_after)
      break if hits.empty?

      staged_rows, batch_without_doc_id = stage_batch(hits, query_ids, insert)
      total_rows += staged_rows
      total_hits += hits.length
      without_doc_id += batch_without_doc_id
      logger.info("Events batch #{batch_number}: #{hits.length} hits -> #{staged_rows} staged rows")

      remaining -= hits.length
      break unless search_after
    end

    Ltr::DatasetAggregation::DroppedEvents.report_missing_doc_id(total_hits, without_doc_id, context.doc_id_field)
    [total_rows, query_ids]
  ensure
    insert&.close
  end

  private

    attr_reader :staging, :context, :batch_size, :n_events, :logger, :fetch

    def db
      staging.db
    end

    def stage_batch(hits, query_ids, insert)
      rows, without_doc_id = event_rows_for(hits, query_ids)
      db.transaction { rows.each { |row| insert.execute(row) } }
      [rows.length, without_doc_id]
    end

    def event_rows_for(hits, query_ids)
      without_doc_id = 0
      rows = hits.filter_map do |event|
        query_id = event[context.query_id_field]
        doc_id = Ltr::DatasetAggregation::DroppedEvents.doc_id(event, context.doc_id_field)
        without_doc_id += 1 if doc_id.nil?
        next if query_id.blank? || doc_id.nil?

        query_ids << query_id
        [query_id.to_s, doc_id.to_s, event["action_name"].to_s]
      end
      [rows, without_doc_id]
    end
end
