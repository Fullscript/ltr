# frozen_string_literal: true

# Loads UBI events and queries from OpenSearch into memory.

class Ltr::DatasetAggregation::UbiDataLoader < Ltr::DatasetAggregation::UbiDataLoaderBase
  DEFAULT_BATCH_SIZE = 100

  # Loads up to `n_events` cascade-action events from OpenSearch, then the queries for the query IDs of those events.
  # Raises `Ltr::ConfigurationError` if `conversion_rate_targets` is empty, a `conversion_features` action is not a cascade action, a cascade action's `<action>_count` column is not a usable name, or `additional_qid_fields` is not an array of strings, holds a bad, reserved or repeated name, or names an `<action>_count` column. Raises `ArgumentError` if the dates, the event count or the custom filters are invalid.
  # Returns a hash with `:queries` and `:events`.
  def call
    validate_inputs!
    result = load_events_and_queries
    logger.info("UBI data loading completed. Queries: #{result[:queries]&.length || 0}, Events: #{result[:events]&.length || 0}")
    result
  end

  private

    def default_batch_size
      DEFAULT_BATCH_SIZE
    end

    def load_events_and_queries
      events = load_events_data
      logger.info("Events loaded: #{events.length} total events")

      query_ids = extract_query_ids_from_events(events)
      logger.info("Found #{query_ids.length} unique query IDs")

      queries = fetch_queries_by_ids(query_ids)
      logger.info("Queries fetched: #{queries.length} total queries")

      { queries: queries, events: events }
    end

    def load_events_data
      events = []
      search_after = nil
      remaining = n_events
      batch_count = 0

      while remaining > 0
        current_batch_size = [remaining, batch_size].min
        batch_count += 1
        logger.info("Processing batch #{batch_count}, requesting #{current_batch_size} events, #{remaining} remaining")

        result = search_events(current_batch_size, search_after)

        hits = extract_hits(result)
        logger.info("Batch #{batch_count} returned #{hits.length} events")
        break if hits.empty?

        events.concat(hits)
        remaining -= hits.length
        search_after = extract_search_after(result)
        break unless search_after
      end

      events
    end

    def search_events(size, search_after)
      query = build_query_for_events(custom_events_filters)
      search_body = build_search_body(events_index, query, events_source_fields, size, search_after: search_after)
      retry_opensearch { |client| client.search(search_body) }
    end

    def build_query_for_events(additional_filters)
      filters = [date_range_filter, cascade_actions_filter]
      filters.concat(additional_filters)
      { bool: { filter: filters.compact } }
    end

    def build_search_body(index, query, source_fields, size, search_after: nil)
      search_body = {
        query: query,
        size: size,
        sort: SEARCH_SORT,
        _source: source_fields,
      }
      search_body[:search_after] = search_after if search_after

      {
        index: index,
        body: search_body,
      }
    end

    def extract_query_ids_from_events(events)
      events.filter_map { |event| event[config.query_id_field] }.uniq
    end

    def fetch_queries_by_ids(query_ids)
      return [] if query_ids.empty?

      queries = []
      batch_count = 0

      query_ids.each_slice(batch_size) do |batch_query_ids|
        batch_count += 1
        logger.info("Processing query batch #{batch_count}, size: #{batch_query_ids.length}")

        hits = fetch_query_pages(batch_query_ids)
        logger.info("Query batch #{batch_count} returned #{hits.length} queries")
        queries.concat(hits)
      end

      queries
    end

    def fetch_query_pages(batch_query_ids)
      hits = []
      search_after = nil

      loop do
        result = search_queries(batch_query_ids, search_after)
        page = extract_hits(result)
        hits.concat(page)
        search_after = extract_search_after(result)
        break if page.length < batch_size || !search_after
      end

      hits
    end

    def search_queries(batch_query_ids, search_after)
      query = build_query_for_query_ids(batch_query_ids)
      search_body = build_search_body(queries_index, query, queries_source_fields, batch_size, search_after: search_after)
      retry_opensearch { |client| client.search(search_body) }
    end

    def build_query_for_query_ids(query_ids)
      query_id_filter = { terms: { config.query_id_field.to_sym => query_ids } }
      filters = custom_queries_filters + [query_id_filter]
      { bool: { filter: filters.compact } }
    end
end
