# frozen_string_literal: true

class Ltr::DatasetAggregation::DatasetBuilder
  # Turns each query and its events into document rows with action counts and scores.
  class QueryAggregator
    def initialize(context)
      @context = context
      @shadowed_scores = Set.new
      methods = context.config.feature_engineering
      @request_feature_engineering = Ltr::DatasetAggregation::RequestFeatureEngineering.new(methods, reserved_names: context.reserved_feature_names) unless methods.blank?
    end

    # Returns a row store with a row for each document at or above the deepest position that has a cascade action.
    # With `cascade_cutoff` off, the documents below it are kept too, with `impression_count` 0.
    # A query with no cascade action adds no rows.
    # Each cascade action has a `<action>_count` column, which is 0 when no event has that action.
    # Queries with the same text and extra qid fields share one `qid`.
    # The `qid` numbers start at 1 and have no gaps. A query that adds no rows takes no number.
    # A number, text or boolean score named like a column the gem writes is left out, and one warning names the scores left out.
    def call(queries_with_events)
      qid_by_query_key = {}
      displayed_rows = 0
      unexamined_rows = 0

      results = Ltr::Data::RowStore.new
      queries_with_events.each do |query_data|
        query_key = build_qid_key(query_data)
        qid = qid_by_query_key.fetch(query_key, qid_by_query_key.size + 1)
        doc_rows, displayed_count = build_features(query_data, qid)
        if doc_rows.any?
          qid_by_query_key[query_key] = qid
          context.query_keys[qid] = query_key
        end
        displayed_rows += displayed_count
        unexamined_rows += doc_rows.count { |row| row[:impression_count].zero? }
        results.concat(doc_rows)
      end

      warn_shadowed_scores
      context.cascade_actions.each { |action| results.update_column(:"#{action}_count") { |count| count || 0 } }
      log_cascade_summary(displayed_rows, results.length - unexamined_rows, unexamined_rows)
      results
    end

    private

      attr_reader :context, :shadowed_scores

      def warn_shadowed_scores
        return if shadowed_scores.empty?

        context.logger.warn(Ltr::DatasetAggregation::CascadeActions.shadowed_scores_warning(shadowed_scores))
      end

      def build_qid_key(query_data)
        key_parts = [query_data["user_query"]]
        context.additional_qid_fields.each do |field|
          key_parts << Ltr::DatasetAggregation::UbiQueryFields.qid_field_value(
            query_data, field, query_id_field: context.query_id_field
          )
        end
        key_parts
      end

      def build_features(data, qid)
        events_by_doc = data["events"].group_by { |event| event[context.doc_id_field].to_s }
        display_positions = Ltr::DatasetAggregation::DisplayPositions.for(
          data, hit_ids_field: context.hit_ids_field, query_id_field: context.query_id_field
        )
        capped_counts_by_doc, cutoff_position = compute_cascade_cutoff_and_counts(display_positions, events_by_doc)
        return [[], display_positions.size] if cutoff_position.zero?

        scores_by_doc = Ltr::DatasetAggregation::UbiQueryFields.scores_by_doc(
          data, query_id_field: context.query_id_field
        ) || {}
        generated_by_doc = @request_feature_engineering&.derive(scores_by_doc.slice(*display_positions.keys))
        rows = display_positions.filter_map do |doc_id, position|
          examined = position <= cutoff_position
          next if context.cascade_cutoff && !examined

          build_doc_row(data, qid, doc_id, position, examined, capped_counts_by_doc[doc_id], scores_by_doc[doc_id], generated_by_doc&.[](doc_id))
        end

        [rows, display_positions.size]
      end

      def compute_cascade_cutoff_and_counts(display_positions, events_by_doc)
        capped_counts_by_doc = {}
        cutoff_position = 0

        events_by_doc.each do |doc_id, doc_events|
          position = display_positions[doc_id]
          next unless position

          capped_counts = capped_action_counts(doc_events)
          capped_counts_by_doc[doc_id] = capped_counts
          cutoff_position = position if position > cutoff_position && cascade_action_present?(capped_counts)
        end

        [capped_counts_by_doc, cutoff_position]
      end

      # An action repeated on one document still counts once.
      def capped_action_counts(events)
        events.group_by { |event| event["action_name"] }
          .transform_values { 1 }
      end

      def cascade_action_present?(capped_counts)
        context.cascade_actions.any? { |action| capped_counts[action].to_i > 0 }
      end

      def build_doc_row(data, qid, doc_id, position, examined, capped_counts, scores, generated)
        doc_features = create_base_doc_features(qid, data["user_query"], data["timestamp"], doc_id)
        doc_features[:original_position] = position
        doc_features[:impression_count] = examined ? 1 : 0
        add_action_counts!(doc_features, capped_counts)
        add_scores!(doc_features, scores, generated)
        doc_features
      end

      def create_base_doc_features(qid, user_query, timestamp, doc_id)
        {
          :qid => qid,
          :user_query => user_query,
          :timestamp => timestamp,
          context.doc_id_field.to_sym => doc_id,
          :query_length_tokens => Ltr::DatasetAggregation::DerivedFeatures.query_length_tokens(user_query),
        }
      end

      def add_action_counts!(doc_features, capped_counts)
        return unless capped_counts

        capped_counts.each do |action_name, count|
          doc_features[:"#{action_name}_count"] = count
        end
      end

      def add_scores!(doc_features, scores, generated)
        columns = Ltr::DatasetAggregation::DerivedFeatures.score_columns(scores) do |name, _|
          next false unless context.reserved_feature?(name)

          shadowed_scores << name.to_sym
          true
        end
        @request_feature_engineering&.merge_columns!(columns, generated)
        columns.each do |name, score_value|
          doc_features[name] = score_value
          context.feature_names << name
        end
      end

      def log_cascade_summary(displayed_rows, examined_rows, unexamined_rows)
        if context.cascade_cutoff
          context.logger.info("Cascade examination: #{displayed_rows} -> #{examined_rows} rows (#{displayed_rows - examined_rows} dropped as unexamined)")
        else
          context.logger.info("Cascade examination: #{displayed_rows} rows, #{examined_rows} examined, " \
            "#{unexamined_rows} kept with zero impressions")
        end
      end
  end
end
