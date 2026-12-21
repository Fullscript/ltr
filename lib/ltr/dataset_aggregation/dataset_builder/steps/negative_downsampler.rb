# frozen_string_literal: true

class Ltr::DatasetAggregation::DatasetBuilder
  # Drops rows with no impressions so each query keeps a capped number of negatives.
  class NegativeDownsampler
    def initialize(context)
      @context = context
    end

    # Keeps at most `ceil(positive rows * negative_downsample_ratio)` rows with no impressions in each query.
    # The rows to drop are picked by a hash rank, so the `ruby` and `sqlite` engines drop the same rows.
    # A query with no positive rows loses all its rows with no impressions.
    # Returns the kept rows in their old order.
    def call(aggregated_data)
      positives, negatives = positive_counts_and_negative_indices(aggregated_data)
      dropped = indices_to_drop(aggregated_data, positives, negatives)

      negative_count = negatives.sum { |_qid, indices| indices.length }
      context.logger.info("Downsampled negatives (ratio #{context.negative_downsample_ratio}): " \
        "#{negative_count} -> #{negative_count - dropped.size}")
      sampled = aggregated_data.select_indices((0...aggregated_data.length).reject { |index| dropped.include?(index) })
      prune_empty_generated_columns(sampled) unless dropped.empty?
      sampled
    end

    private

      attr_reader :context

      def prune_empty_generated_columns(rows)
        methods = context.config.feature_engineering
        return if methods.blank?

        request_feature_engineering = Ltr::DatasetAggregation::RequestFeatureEngineering.new(methods, reserved_names: context.reserved_feature_names)
        rows.keys.each do |name|
          rows.delete_column(name) if request_feature_engineering.generated_name?(name) && rows.pluck(name).all?(&:nil?)
        end
      end

      def positive_counts_and_negative_indices(aggregated_data)
        qids = aggregated_data.pluck(:qid)
        impressions = aggregated_data.pluck(:impression_count)
        positives = Hash.new(0)
        negatives = Hash.new { |hash, qid| hash[qid] = [] }
        qids.each_with_index do |qid, index|
          impressions[index].to_i.zero? ? negatives[qid] << index : positives[qid] += 1
        end
        [positives, negatives]
      end

      def indices_to_drop(aggregated_data, positives, negatives)
        doc_ids = aggregated_data.pluck(context.doc_id_field.to_sym)
        negatives.each_with_object(Set.new) do |(qid, indices), dropped|
          cap = (positives[qid] * context.negative_downsample_ratio).ceil
          ranked = indices.sort_by { |index| [negative_rank(qid, doc_ids[index]), doc_ids[index].to_s] }
          dropped.merge(ranked.drop(cap))
        end
      end

      def negative_rank(qid, doc_id)
        Ltr::DatasetAggregation::NegativeRank.for(context.random_seed, context.query_keys.fetch(qid), doc_id)
      end
  end
end
