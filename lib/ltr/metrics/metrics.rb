# frozen_string_literal: true

# Calculates ranking metrics such as NDCG, MAP, MRR, precision and recall.

class Ltr::Metrics::Metrics
  class << self
    # Returns NDCG for one ranked list, or 0.0 when the ideal DCG is zero.
    # Docs with equal predictions share the average of their gains, as sklearn's `ndcg_score` does.
    def ndcg_score(ranked, ideal, k: nil, exp_gain: false)
      validate_k!(k)
      raise ArgumentError, "ideal must contain numeric relevance scores." unless ideal.all?(Numeric)
      dcg = discounted_sum(tie_averaged_gains(ranked, ideal, exp_gain).first(k || ranked.size))

      ideal_sorted_true = ideal.sort.reverse
      ideal_sorted_true = ideal_sorted_true.first(k) if k
      ideal_dcg = dcg_score(ideal_sorted_true, exp_gain: exp_gain)

      return 0.0 if ideal_dcg == 0.0
      dcg / ideal_dcg
    end

    # DCG = sum of gain / log2(position + 1), with positions starting at 1.
    def dcg_score(relevance_scores, exp_gain: false)
      discounted_sum(relevance_scores.map { |relevance| gain(relevance.to_f, exp_gain) })
    end

    # Returns the average precision of one ranked list.
    # It divides by all relevant items, including those below the cutoff `k`. It returns 0.0 when there are none.
    def map_score(ranked, ideal, min_relevance_grade: 1, k: nil, order: nil)
      validate_k!(k)
      indices = order || descending_indices(ranked)
      indices = indices.first(k) if k

      hits = 0
      sum_precisions = 0.0
      relevant_ideal_count = ideal.count { |l| relevant?(l, min_relevance_grade) }

      indices.each_with_index do |idx, i|
        if relevant?(ideal[idx], min_relevance_grade)
          hits += 1
          sum_precisions += hits.to_f / (i + 1)
        end
      end

      denom = relevant_ideal_count
      denom.zero? ? 0.0 : sum_precisions / denom
    end

    # Returns the reciprocal rank of the first relevant item, or 0.0 if there is none.
    def mrr_score(ranked, ideal, min_relevance_grade: 1, k: nil, order: nil)
      validate_k!(k)
      indices = order || descending_indices(ranked)
      indices = indices.first(k) if k

      indices.each_with_index do |idx, i|
        return 1.0 / (i + 1) if relevant?(ideal[idx], min_relevance_grade)
      end
      0.0
    end

    # Returns the share of the top `k` items that are relevant.
    # It divides by `k` even when the list is shorter. Without `k` it divides by the list size.
    def precision_score(ranked, ideal, min_relevance_grade: 1, k: nil, order: nil)
      validate_k!(k)
      indices = order || descending_indices(ranked)
      indices = indices.first(k) if k
      return 0.0 if indices.empty?

      relevant_count = indices.count { |idx| relevant?(ideal[idx], min_relevance_grade) }
      relevant_count.to_f / (k || indices.size)
    end

    # Returns the share of all relevant items that appear in the top `k`.
    def recall_score(ranked, ideal, min_relevance_grade: 1, k: nil, order: nil)
      validate_k!(k)
      indices = order || descending_indices(ranked)
      indices = indices.first(k) if k
      relevant_total = ideal.count { |l| relevant?(l, min_relevance_grade) }
      return 0.0 if relevant_total.zero?
      relevant_found = indices.count { |idx| relevant?(ideal[idx], min_relevance_grade) }
      relevant_found.to_f / relevant_total
    end

    # Returns the positions of `ranked` ordered from the highest value to the lowest.
    # Equal values come out in no guaranteed order.
    def descending_indices(ranked)
      ranked.each_with_index.sort_by { |val, idx| -val }.map(&:last)
    end

    # Returns true when `label` is at least `min_relevance_grade`.
    def relevant?(label, min_relevance_grade)
      label >= min_relevance_grade
    end

    # Returns the lowest label value whose share of items at or above it is at most `100 - percentile` percent.
    # When no value fits, such as when all labels tie, it returns the highest label.
    # Raises `ArgumentError` for an empty list or a percentile that is not strictly between 0 and 100.
    def relevance_threshold(labels, percentile)
      raise ArgumentError, "percentile must be between 0 and 100 exclusive." unless percentile > 0 && percentile < 100
      raise ArgumentError, "labels cannot be empty." if labels.empty?

      sorted = labels.map(&:to_f).sort
      count = sorted.length
      requested_share = (100 - percentile) / 100.0

      sorted.each_with_index do |value, index|
        first_occurrence_of_value = index.zero? || sorted[index - 1] != value
        next unless first_occurrence_of_value

        relevant_share = (count - index).fdiv(count)
        return value if relevant_share <= requested_share
      end

      sorted.last
    end

    private

      def validate_k!(k)
        return if k.nil?
        raise ArgumentError, "k must be greater than 0 if specified." if k < 1
      end

      def discounted_sum(gains)
        gains.each_with_index.sum { |gain_value, i| gain_value / Math.log2(i + 2) }
      end

      def tie_averaged_gains(ranked, ideal, exp_gain)
        ranked.each_index.group_by { |i| ranked[i].to_f }.sort_by { |score, _| -score }.flat_map do |_, tied|
          mean_gain = tied.sum { |i| gain(ideal[i].to_f, exp_gain) } / tied.size
          Array.new(tied.size, mean_gain)
        end
      end

      def gain(relevance, exp_gain)
        exp_gain ? (2**relevance) - 1 : relevance
      end
  end
end
