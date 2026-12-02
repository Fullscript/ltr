# frozen_string_literal: true

# Builds UBI query and event records from search data.
# Checks the arguments and normalizes timestamps.

class Ltr::Ubi
  class << self
    # Builds a UBI query record from one search. Optional fields that are nil are left out.
    # `config` is the model's `Ltr::ConfigLoader`. Its `query_id_field` and `hit_ids_field` name the keys.
    # Raises ArgumentError when an argument is missing or has the wrong type.
    # The timestamp becomes a UTC ISO8601 string. A `Time` is converted on a copy. A string without an offset is read as local time.
    def query(config:, query_id:, user_query:, timestamp:, scores:, hit_ids:,
      application: nil, client_id: nil, query_response_id: nil)
      validate_query_args!(config, query_id, user_query, timestamp, scores, hit_ids, application, client_id, query_response_id)

      {
        config.query_id_field => query_id,
        "user_query" => user_query,
        "timestamp" => normalize_timestamp(timestamp),
        "query_attributes" => { "scores" => scores },
        config.hit_ids_field => hit_ids,
      }.merge({
        "application" => application,
        "client_id" => client_id,
        "query_response_id" => query_response_id,
      }.compact)
    end

    # Builds a UBI event record for one user action on a document.
    # `config` is the model's `Ltr::ConfigLoader`. Its `query_id_field` and `doc_id_field` name the keys.
    # Raises ArgumentError when an argument is missing or has the wrong type.
    # The timestamp becomes a UTC ISO8601 string. A `Time` is converted on a copy. A string without an offset is read as local time.
    def event(config:, query_id:, action_name:, doc_id:, timestamp:)
      validate_event_args!(config, query_id, action_name, doc_id, timestamp)

      {
        config.query_id_field => query_id,
        "action_name" => action_name,
        "event_attributes" => { config.doc_id_field => doc_id },
        "timestamp" => normalize_timestamp(timestamp),
      }
    end

    private

      def validate_query_args!(config, query_id, user_query, timestamp, scores, hit_ids, application, client_id, query_response_id)
        raise ArgumentError, "Config must be a Ltr::ConfigLoader." unless config.is_a?(Ltr::ConfigLoader)
        raise ArgumentError, "Query id must be a non-blank string." if query_id.blank? || !query_id.is_a?(String)
        raise ArgumentError, "User query must be a non-blank string." if user_query.blank? || !user_query.is_a?(String)
        raise ArgumentError, "Timestamp is required." if timestamp.nil?
        raise ArgumentError, "Scores must be a non-empty hash." unless scores.is_a?(Hash) && !scores.empty?
        raise ArgumentError, "Each scores entry must be a hash of score name to value." unless scores.values.all? { |v| v.is_a?(Hash) }
        raise ArgumentError, "Hit ids must be a non-empty array." unless hit_ids.is_a?(Array) && !hit_ids.empty?
        raise ArgumentError, "Application must be a string if given." if application && !application.is_a?(String)
        raise ArgumentError, "Client id must be a string if given." if client_id && !client_id.is_a?(String)
        raise ArgumentError, "Query response id must be a string if given." if query_response_id && !query_response_id.is_a?(String)
      end

      def validate_event_args!(config, query_id, action_name, doc_id, timestamp)
        raise ArgumentError, "Config must be a Ltr::ConfigLoader." unless config.is_a?(Ltr::ConfigLoader)
        raise ArgumentError, "Query id must be a non-blank string." if query_id.blank? || !query_id.is_a?(String)
        raise ArgumentError, "Action name must be a non-blank string." if action_name.blank? || !action_name.is_a?(String)
        raise ArgumentError, "Doc id must be a non-blank string." if doc_id.blank? || !doc_id.is_a?(String)
        raise ArgumentError, "Timestamp is required." if timestamp.nil?
      end

      def normalize_timestamp(timestamp)
        case timestamp
        when Time, DateTime, ActiveSupport::TimeWithZone
          timestamp.getutc.iso8601
        when Date
          timestamp.to_time(:utc).iso8601
        when String
          validate_iso8601_string!(timestamp)
        else
          raise ArgumentError, "Timestamp must be a Time, Date, or ISO8601 string."
        end
      end

      def validate_iso8601_string!(timestamp)
        Time.iso8601(timestamp).utc.iso8601
      rescue ArgumentError
        raise ArgumentError, "Timestamp string must be valid ISO8601."
      end
  end
end
