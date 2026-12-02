# frozen_string_literal: true

class Ltr::DatasetAggregation::DatasetBuilder
  # Drops queries that have fewer documents than the configured minimum.
  class DatasetFilters
    def initialize(context)
      @context = context
    end

    # Returns a new row store without the queries that have fewer rows than `min_documents_per_query`.
    # The kept queries keep their relative order and take `qid`s from 1 with no gaps.
    def filter_queries_below_min_documents(aggregated_data)
      groups = aggregated_data.group_by { |row| row[:qid] }
      kept_groups = groups.select { |_qid, rows| rows.length >= context.min_documents_per_query }
      new_qid_by_qid = kept_groups.keys.sort.each.with_index(1).to_h

      kept = Ltr::Data::RowStore.new
      kept_groups.each_value { |rows| kept.concat(rows) }
      kept.update_column(:qid) { |qid| new_qid_by_qid.fetch(qid) }

      context.logger.info("Filtered queries below min_documents_per_query (#{context.min_documents_per_query}): #{aggregated_data.length} -> #{kept.length}")
      kept
    end

    private

      attr_reader :context
  end
end
