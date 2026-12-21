# frozen_string_literal: true

# Computes features derived from the query text and the BM25 scores.

module Ltr::DatasetAggregation::DerivedFeatures
  BM25_PREFIX = "bm25_"
  BM25_FIELDS_MATCHED = "bm25_fields_matched"

  class << self
    # Returns the number of words in the query text.
    def query_length_tokens(user_query)
      user_query.to_s.split.length
    end

    # Text is a feature too, which one-hot encoding turns into columns.
    def scalar_scores(scores)
      scores.each_with_object({}) do |(name, value), kept|
        scalar = scalar_score(value)
        kept[name] = scalar unless scalar.nil?
      end
    end

    def scalar_score(value)
      case value
      when true then 1
      when false then 0
      when Numeric, String then value
      end
    end

    # Returns the feature columns for one document's scores, as symbol keys: each scalar score, then bm25_fields_matched.
    # The block sees each normalized score and returns true to leave it out, for example a reserved name.
    def score_columns(scores, &drop_score)
      kept = scalar_scores(scores)
      kept.delete_if(&drop_score) if drop_score
      kept.to_h { |name, value| [name.to_sym, value] }
        .merge(BM25_FIELDS_MATCHED.to_sym => bm25_fields_matched(kept))
    end

    # Counts the field groups with a positive BM25 score. "bm25_title_en" and "bm25_title_fr" are one group, "title".
    def bm25_fields_matched(scores)
      scores.each_with_object(Set.new) do |(name, value), families|
        name_s = name.to_s
        next unless name_s.start_with?(BM25_PREFIX) && name_s != BM25_FIELDS_MATCHED && value.to_f > 0

        families << name_s.delete_prefix(BM25_PREFIX).split("_").first
      end.size
    end
  end
end
