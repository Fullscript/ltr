# frozen_string_literal: true

# Finds the display position of each document in a query result.

module Ltr::DatasetAggregation::DisplayPositions
  class << self
    # Returns a hash of document ID to display position, starting at 1.
    # Only documents that are in the hit IDs and have a non-empty score hash are included.
    # Raises `Ltr::InvalidDatasetError` if `query_attributes` or its `scores` is present and not a hash.
    def for(query, hit_ids_field:, query_id_field:)
      hit_ids = query[hit_ids_field]

      # Positions start at 1. A document listed twice keeps its first position.
      positions = hit_ids.each_with_index.with_object({}) do |(doc_id, index), acc|
        acc[doc_id.to_s] ||= index + 1
      end

      scores_by_doc = Ltr::DatasetAggregation::UbiQueryFields.scores_by_doc(query, query_id_field: query_id_field) || {}
      scores_by_doc.each_with_object({}) do |(doc_id, scores), result|
        position = positions[doc_id.to_s]
        result[doc_id] = position if position && scores.is_a?(Hash) && !scores.empty?
      end
    end
  end
end
