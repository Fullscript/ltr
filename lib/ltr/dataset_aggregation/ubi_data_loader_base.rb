# frozen_string_literal: true

# Base class for the UBI data loaders.
# Handles the date range (whole UTC days), filters, batch size and OpenSearch retries.
# Both loaders fetch only events whose action is a cascade action, so `n_events` counts the same events in both.

class Ltr::DatasetAggregation::UbiDataLoaderBase
  extend Ltr::Callable

  MAX_RETRIES = 5
  # The 4xx statuses that mean "try again later" (request timeout, too many requests).
  RETRYABLE_CLIENT_STATUSES = [408, 429].freeze
  RETRY_BACKOFF_SECONDS = 10
  SEARCH_SORT = [{ timestamp: { order: :desc } }, { _doc: { order: :asc } }].freeze
  QUERY_SOURCE_FIELDS = %w[user_query query_attributes timestamp].freeze
  EVENT_SOURCE_FIELDS = %w[action_name event_attributes].freeze

  def initialize(config, start_date: nil, end_date: nil, n_events: nil, custom_queries_filters: nil, custom_events_filters: nil)
    @config = config
    # Read the clock once. Two reads can straddle UTC midnight and move the window by a day.
    today = Time.now.utc.to_date
    @start_date = start_date || today - config.ubi_data_loader.dig("max_days_ago")
    @end_date = end_date || today
    @n_events = n_events || default_n_events
    @custom_queries_filters = custom_queries_filters || config_custom_filters("queries")
    @custom_events_filters = custom_events_filters || config_custom_filters("events")
    @batch_size = config.ubi_data_loader["batch_size"] || default_batch_size
  end

  private

    attr_reader :config, :start_date, :end_date, :n_events, :custom_queries_filters, :custom_events_filters, :batch_size

    def default_n_events
      config.ubi_data_loader.dig("n_events")
    end

    def config_custom_filters(query_type)
      return [] unless config.respond_to?(:custom_filters)

      custom_filters_path = config.custom_filters
      return [] if custom_filters_path.blank?

      @custom_filters_yaml ||= YAML.load_file(custom_filters_path)
      @custom_filters_yaml[query_type] || []
    end

    def validate_inputs!
      raise ArgumentError, "Start and end dates must be Date objects (UTC dates)" unless [start_date, end_date].all? { |date| date.instance_of?(Date) }
      raise ArgumentError, "Start date cannot be after end date" if start_date > end_date
      raise ArgumentError, "Number of events must be positive" if n_events <= 0
      raise ArgumentError, "Custom queries filters must be an array" if !custom_queries_filters.is_a?(Array)
      raise ArgumentError, "Custom events filters must be an array" if !custom_events_filters.is_a?(Array)
      Ltr::ConfigValidator.new(config.config).validate_aggregation!
    end

    def cascade_actions
      @cascade_actions ||= Ltr::DatasetAggregation::CascadeActions.for(config.dataset_builder["conversion_rate_targets"] || [])
    end

    def queries_source_fields
      additional_qid_fields = config.dataset_builder["additional_qid_fields"] || []
      [config.query_id_field, *QUERY_SOURCE_FIELDS, config.hit_ids_field, *additional_qid_fields.map(&:to_s)].uniq
    end

    def events_source_fields
      [config.query_id_field, *EVENT_SOURCE_FIELDS]
    end

    def cascade_actions_filter
      { terms: { action_name: cascade_actions } }
    end

    def date_range_filter
      {
        range: {
          timestamp: {
            gte: "#{start_date.iso8601}T00:00:00Z",
            lte: "#{end_date.iso8601}T23:59:59Z",
          },
        },
      }
    end

    def extract_hits(search_result)
      search_result.dig("hits", "hits")&.pluck("_source") || []
    end

    def extract_search_after(result)
      result.dig("hits", "hits", -1, "sort")
    end

    def queries_index
      config.ubi_data_loader.dig("index", "queries")
    end

    def events_index
      config.ubi_data_loader.dig("index", "events")
    end

    def opensearch_client
      @opensearch_client ||= build_opensearch_client
    end

    def build_opensearch_client
      url = config.ubi_data_loader.dig("opensearch", "url")
      username = config.ubi_data_loader.dig("opensearch", "username")
      password = config.ubi_data_loader.dig("opensearch", "password")

      raise ArgumentError, "OpenSearch URL is required" if url.blank?

      Ltr::OptionalDependency.require!("opensearch-ruby", feature: "loading UBI data from OpenSearch")
      ::OpenSearch::Client.new(Ltr.config.opensearch_connect_options(url, username, password))
    end

    def retry_opensearch
      retries = 0
      client = opensearch_client
      begin
        yield client
      rescue Faraday::ConnectionFailed, Faraday::TimeoutError, OpenSearch::Transport::Transport::ServerError => e
        raise e unless retryable?(e)

        logger.warn("OpenSearch request failed (attempt #{retries + 1}/#{MAX_RETRIES}): #{e.message}")
        raise e if (retries += 1) >= MAX_RETRIES
        sleep(RETRY_BACKOFF_SECONDS * retries)
        retry
      end
    end

    # The gem makes every HTTP status error a `ServerError`, so a 4xx has to be told apart by its status.
    def retryable?(error)
      return true unless error.is_a?(OpenSearch::Transport::Transport::ServerError)

      status = http_status(error)
      !status.nil? && (status >= 500 || RETRYABLE_CLIENT_STATUSES.include?(status))
    end

    # The gem starts the message of every HTTP error with the status, like `[404] ...`, whether it maps a class or not.
    def http_status(error)
      error.message[/\A\[(\d{3})\]/, 1]&.to_i
    end

    def logger
      Ltr.config.logger
    end
end
