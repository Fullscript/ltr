# frozen_string_literal: true

class Ltr::DatasetAggregation::DatasetBuilder
  # Cleans the UBI queries and events and joins the events to their queries.
  class UbiJoiner
    def initialize(context)
      @context = context
    end

    # Drops queries with a blank `user_query`, a blank query ID or no `scores`.
    # Keeps the first query for each query ID. The loader returns queries newest first.
    # Drops a query ID whose first query has no hit IDs.
    # Drops events with no known query ID, no document ID or no action name.
    # Logs how many cascade-action events with a document ID were dropped because their query ID is not among the cleaned queries.
    # Raises `ArgumentError` if no query is left and some were dropped for having no hit IDs, which means `hit_ids_field` is wrong.
    # Raises `ArgumentError` if no cascade-action event has a document ID, which means `doc_id_field` is wrong.
    # Strips and downcases `user_query` in the query hashes it is given.
    # Returns copies of the queries that have events, each with an `events` list.
    def call(queries, events)
      queries = clean_queries(queries, doc_less_query_ids(events))
      valid_query_ids = extract_query_ids_from_queries(queries)
      context.logger.info("Found #{valid_query_ids.length} valid, unique query IDs")

      events = clean_events(events, valid_query_ids)
      valid_query_ids.clear
      queries_with_events = join_events_to_queries(queries, events)
      queries.clear
      events.clear
      context.logger.info("Queries with events: #{queries_with_events.length}")
      queries_with_events
    end

    private

      attr_reader :context

      # The sqlite engine only loads queries that a document-ID event references. A scoreless query
      # that only document-less events reference is dropped without a warning, so both engines log the same.
      def clean_queries(queries, doc_less_query_ids)
        normalized = queries.map { |query| normalize_query(query, doc_less_query_ids) }
        scored = normalized.grep(Hash)
        unique = keep_first_per_query_id(scored)
        cleaned, without_hit_ids = unique.partition { |query| hit_ids?(query) }
        log_query_cleaning(queries.length, cleaned, without_hit_ids, normalized.count(:no_scores))
        cleaned
      end

      def normalize_query(query, doc_less_query_ids)
        user_query = query["user_query"]
        return nil if user_query.nil?

        normalized_text = user_query.strip.downcase
        return nil if normalized_text.empty? || query[context.query_id_field].blank?

        if Ltr::DatasetAggregation::UbiQueryFields.scores_by_doc(query, query_id_field: context.query_id_field).nil?
          return nil if doc_less_query_ids.include?(query[context.query_id_field].to_s)

          return :no_scores
        end

        query["user_query"] = normalized_text
        query
      end

      # Returns the query IDs that events reference, but only through events with no document ID.
      def doc_less_query_ids(events)
        with_doc_id = events.filter_map { |event| event[context.query_id_field].to_s if doc_id_present?(event) }.to_set
        without_doc_id = events.filter_map { |event| event[context.query_id_field].to_s unless doc_id_present?(event) }.to_set
        without_doc_id - with_doc_id
      end

      def hit_ids?(query)
        Ltr::DatasetAggregation::UbiQueryFields.hit_ids?(query, hit_ids_field: context.hit_ids_field)
      end

      def log_query_cleaning(original_count, cleaned, without_hit_ids, without_scores)
        context.logger.info("Query cleaning: #{original_count} -> #{cleaned.length} (#{original_count - cleaned.length} removed)")
        Ltr::DatasetAggregation::SkippedQueries.report_without_scores(context.logger, without_scores)
        missing_ids = without_hit_ids.pluck(context.query_id_field)
        Ltr::DatasetAggregation::MissingHitIds.report(
          context.logger, missing_ids.length, missing_ids,
          kept: cleaned.any?, hit_ids_field: context.hit_ids_field
        )
      end

      def keep_first_per_query_id(queries)
        unique = queries.uniq { |query| query[context.query_id_field].to_s }
        duplicates = queries.length - unique.length
        Ltr::DatasetAggregation::SkippedQueries.report_duplicates(context.logger, duplicates)
        unique
      end

      def extract_query_ids_from_queries(queries)
        queries.map { |query| query[context.query_id_field].to_s }.to_set
      end

      def clean_events(events, valid_query_ids)
        original_count = events.length
        cleaned_events = events.filter do |event|
          event_query_id = event[context.query_id_field]
          event_query_id.present? && valid_query_ids.include?(event_query_id.to_s) &&
            doc_id_present?(event) && event["action_name"].present?
        end
        context.logger.info("Event cleaning: #{original_count} -> #{cleaned_events.length} (#{original_count - cleaned_events.length} removed)")
        report_missing_doc_id(events)
        report_orphan_events(events, valid_query_ids)
        cleaned_events
      end

      def report_orphan_events(events, valid_query_ids)
        orphans = events.count do |event|
          event_query_id = event[context.query_id_field]
          event_query_id.present? && !valid_query_ids.include?(event_query_id.to_s) &&
            context.cascade_actions.include?(event["action_name"]) &&
            doc_id_present?(event)
        end
        Ltr::DatasetAggregation::DroppedEvents.report_orphan_events(context.logger, orphans)
      end

      def doc_id_present?(event)
        !Ltr::DatasetAggregation::DroppedEvents.doc_id_missing?(event, context.doc_id_field)
      end

      def report_missing_doc_id(events)
        cascade_events = events.select { |event| context.cascade_actions.include?(event["action_name"]) }
        without_doc_id = cascade_events.count { |event| Ltr::DatasetAggregation::DroppedEvents.doc_id_missing?(event, context.doc_id_field) }
        Ltr::DatasetAggregation::DroppedEvents.report_missing_doc_id(cascade_events.length, without_doc_id, context.doc_id_field)
      end

      def join_events_to_queries(queries, events)
        events_by_query = events.group_by { |event| event[context.query_id_field].to_s }
        add_events_to_queries(queries, events_by_query)
      end

      def add_events_to_queries(queries, events_by_query)
        queries.filter_map do |query|
          associated_events = events_by_query[query[context.query_id_field].to_s] || []
          next if associated_events.empty?

          doc_events = associated_events.map do |event|
            {
              "action_name" => event["action_name"],
              context.doc_id_field => Ltr::DatasetAggregation::DroppedEvents.doc_id(event, context.doc_id_field)&.to_s,
            }.compact
          end

          query.merge("events" => doc_events)
        end
      end
  end
end
