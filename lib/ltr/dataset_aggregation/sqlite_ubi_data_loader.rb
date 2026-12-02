# frozen_string_literal: true

# Loads UBI events and queries from OpenSearch into the SQLite staging database.

class Ltr::DatasetAggregation::SqliteUbiDataLoader < Ltr::DatasetAggregation::UbiDataLoaderBase
  DEFAULT_BATCH_SIZE = 10_000

  def initialize(config, staging, context, start_date: nil, end_date: nil, n_events: nil,
    custom_queries_filters: nil, custom_events_filters: nil)
    super(config, start_date: start_date, end_date: end_date, n_events: n_events,
                  custom_queries_filters: custom_queries_filters,
                  custom_events_filters: custom_events_filters)
    @staging = staging
    @context = context
  end

  # Stages the events with a cascade action, then the queries of those events, in the SQLite database.
  # Raises `Ltr::ConfigurationError` if `conversion_rate_targets` is empty, a `conversion_features` action is not a cascade action, a cascade action's `<action>_count` column is not a usable name, or `additional_qid_fields` is not an array of strings, holds a bad, reserved or repeated name, or names an `<action>_count` column. Raises `ArgumentError` if the dates, the event count or the custom filters are invalid.
  def call
    validate_inputs!
    staging.create_schema!

    event_rows, query_ids = event_stager.stage_events
    logger.info("Staged #{event_rows} cascade-action event rows, #{query_ids.length} unique query IDs")

    query_stager.stage_queries(query_ids)
  end

  private

    attr_reader :staging, :context

    def default_batch_size
      DEFAULT_BATCH_SIZE
    end

    def event_stager
      Ltr::DatasetAggregation::SqliteEventStager.new(
        staging: staging, context: context, batch_size: batch_size, n_events: n_events, logger: logger,
        fetch: lambda { |size, search_after|
          result = fetch_events(size, search_after)
          [extract_hits(result), extract_search_after(result)]
        }
      )
    end

    def fetch_events(size, search_after)
      body = {
        query: events_query,
        size: size,
        sort: SEARCH_SORT,
        _source: events_source_fields,
      }
      body[:search_after] = search_after if search_after

      retry_opensearch { |client| client.search(index: events_index, body: body) }
    end

    def events_query
      filters = [date_range_filter, cascade_actions_filter]
      filters.concat(custom_events_filters)
      { bool: { filter: filters.compact } }
    end

    def query_stager
      Ltr::DatasetAggregation::SqliteQueryStager.new(
        staging: staging, context: context, batch_size: batch_size, logger: logger,
        fetch: lambda { |slice_query_ids, search_after|
          result = fetch_queries(slice_query_ids, search_after)
          [extract_hits(result), extract_search_after(result)]
        }
      )
    end

    def fetch_queries(slice_query_ids, search_after)
      body = {
        query: queries_query(slice_query_ids),
        size: batch_size,
        sort: SEARCH_SORT,
        _source: queries_source_fields,
      }
      body[:search_after] = search_after if search_after

      retry_opensearch { |client| client.search(index: queries_index, body: body) }
    end

    def queries_query(slice_query_ids)
      filters = custom_queries_filters + [{ terms: { context.query_id_field => slice_query_ids } }]
      { bool: { filter: filters.compact } }
    end
end
