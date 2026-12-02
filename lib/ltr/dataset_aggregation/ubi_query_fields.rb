# frozen_string_literal: true

# Reads a field from a UBI query record or from its document scores.

module Ltr::DatasetAggregation::UbiQueryFields
  module_function

  # Returns the `scores` hash of a query record, or nil when `query_attributes` is missing or has no `scores`.
  # Raises `Ltr::InvalidDatasetError` naming the query when `query_attributes` or its `scores` is present and not a hash.
  def scores_by_doc(query, query_id_field:)
    query_attributes = query["query_attributes"]
    return nil if query_attributes.nil?

    ensure_hash!(query_attributes, "query_attributes", query, query_id_field)
    scores = query_attributes["scores"]
    ensure_hash!(scores, "query_attributes.scores", query, query_id_field) unless scores.nil?
    scores
  end

  # Returns true if the query has a non-empty array of hit IDs.
  def hit_ids?(query, hit_ids_field:)
    hit_ids = query[hit_ids_field]
    hit_ids.is_a?(Array) && hit_ids.any?
  end

  def ensure_hash!(value, name, query, query_id_field)
    return if value.is_a?(Hash)

    raise Ltr::InvalidDatasetError,
      "ubi_queries record for query #{query[query_id_field].to_s.inspect}: #{name} must be a hash, got #{value.class}"
  end
  private_class_method :ensure_hash!

  # Returns the value of an additional qid field as text, or nil when the query has none.
  # Both engines group queries on this text, so the values 1 and "1" are one group.
  def qid_field_value(query, field, query_id_field:)
    extract_field_value(query, field, query_id_field: query_id_field)&.to_s
  end

  # Returns `query[field]` if the query has that key, even when the value is nil.
  # Otherwise returns the field from the scores of its first document, or nil if that has no such key.
  def extract_field_value(query, field, query_id_field:)
    return query[field] if query.key?(field)

    # A field may sit in the document scores instead of on the query. The first document is used.
    scores = scores_by_doc(query, query_id_field: query_id_field)
    if scores&.any?
      first_doc_scores = scores.values.first
      return first_doc_scores[field] if first_doc_scores.is_a?(Hash) && first_doc_scores.key?(field)
    end

    nil
  end
end
