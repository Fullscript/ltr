# frozen_string_literal: true

class Ltr::DatasetAggregation::DatasetBuilder
  # Combines the rows for each query and document pair into one row.
  class UserQueryAggregator
    def initialize(context)
      @context = context
    end

    # Returns a row store with one row for each `qid`, `user_query` and document ID.
    # Columns that end in `_count` are summed.
    # Score columns come from the row with the most impressions, or the latest `timestamp` if they tie.
    # A row with no `timestamp` loses a tie to a row that has one.
    # A nil or false score is left out.
    # All other columns, including `timestamp`, are dropped.
    def call(query_id_aggregated_data)
      grouped_data = query_id_aggregated_data.group_by do |doc_result|
        [doc_result[:qid], doc_result[:user_query], doc_result[context.doc_id_field.to_sym]]
      end

      all_features = collect_unique_keys(query_id_aggregated_data)
      aggregated_data = Ltr::Data::RowStore.new
      grouped_data.each do |(key, doc_results)|
        qid, user_query, doc_id = key
        result = aggregate_query_doc_group(qid, user_query, doc_id, doc_results, all_features)
        result.delete(:timestamp)
        aggregated_data.append(result)
      end

      aggregated_data
    end

    private

      attr_reader :context

      def collect_unique_keys(data)
        if data.is_a?(Ltr::Data::RowStore)
          data.keys.to_set
        else
          keys = Set.new
          data.each { |row| keys.merge(row.keys) }
          keys
        end
      end

      def aggregate_query_doc_group(qid, user_query, doc_id, doc_results, features)
        doc_id_key = context.doc_id_field.to_sym
        identity_keys = [:qid, :user_query, doc_id_key, :timestamp]
        aggregated_doc_result = { :qid => qid, :user_query => user_query, doc_id_key => doc_id }
        rows = doc_results.is_a?(Ltr::Data::RowStore) ? doc_results.to_a : doc_results
        most_recent_doc_result = rows.max_by { |doc_result| [doc_result[:impression_count].to_i, doc_result[:timestamp].nil? ? 0 : 1, doc_result[:timestamp].to_s] }

        features.each do |key|
          next if identity_keys.include?(key)

          if key.to_s.end_with?("_count")
            aggregated_doc_result[key] = rows.sum { |doc_result| doc_result[key] || 0 }
          elsif context.feature_names.include?(key)
            value = most_recent_doc_result[key]
            aggregated_doc_result[key] = value if value
          end
        end

        aggregated_doc_result
      end
  end
end
