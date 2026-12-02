# frozen_string_literal: true

class Ltr::DatasetAggregation::DatasetBuilder
  # Assigns each unique query to the train, val or test split.
  class SplitAssigner
    def initialize(context)
      @context = context
    end

    # Puts all rows with the same `user_query` in one split, sized by `split_ratios`.
    # The queries are shuffled first if `should_shuffle_data` is set.
    # The test split gets the queries that the rounded train and val counts leave.
    # Returns the rows, with a `split` column, as a `Ltr::Data::RowStore`.
    def call(aggregated_data)
      grouped_by_query = aggregated_data.group_by { |doc_result| doc_result[:user_query] }
      context.logger.info("Grouped into #{grouped_by_query.keys.length} unique queries")

      query_groups = grouped_by_query.keys
      shuffled_queries = context.should_shuffle_data ? shuffle_data(query_groups) : query_groups
      queries_per_split = partition_queries(shuffled_queries)
      log_split_sizes(queries_per_split)

      combined = Ltr::Data::RowStore.new
      queries_per_split.each { |split, queries| append_split_rows(combined, grouped_by_query, queries, split) }
      grouped_by_query.clear

      combined
    end

    private

      attr_reader :context

      def shuffle_data(data)
        data.shuffle(random: Random.new(context.random_seed))
      end

      def partition_queries(shuffled_queries)
        total = shuffled_queries.length
        ratios = context.split_ratios

        train_end = (total * ratios.fetch(Ltr::Data::Splits::TRAIN)).round
        val_end = train_end + (total * ratios.fetch(Ltr::Data::Splits::VAL)).round

        {
          Ltr::Data::Splits::TRAIN => shuffled_queries[0...train_end],
          Ltr::Data::Splits::VAL => shuffled_queries[train_end...val_end] || [],
          Ltr::Data::Splits::TEST => shuffled_queries[val_end..] || [],
        }
      end

      def log_split_sizes(queries_per_split)
        summary = queries_per_split.map { |split, queries| "#{queries.length} #{split}" }.join(", ")
        context.logger.info("Split #{summary} queries")

        starved = queries_per_split.select do |split, queries|
          queries.empty? && context.split_ratios.fetch(split) > 0
        end
        return if starved.empty?

        context.logger.warn(
          "Too few queries for the configured split ratios: #{starved.keys.join(", ")} got none. " \
          "Anything configured to read those splits will fall back to " \
          "'#{Ltr::Data::Splits::FALLBACK}' or fail."
        )
      end

      def append_split_rows(combined, grouped_by_query, queries, split)
        queries.each do |query|
          grouped_by_query[query].each do |row|
            combined.append(row.merge(split: split))
          end
        end
      end
  end
end
