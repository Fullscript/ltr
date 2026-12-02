# frozen_string_literal: true

# Reports the query records skipped for having no hit IDs.

module Ltr::DatasetAggregation::MissingHitIds
  SAMPLE_SIZE = 10

  class << self
    # Logs one warning with `count` and the first `SAMPLE_SIZE` of `query_ids` when `count` is positive.
    # Raises `ArgumentError` after the warning if `kept` is false, which means `hit_ids_field` is wrong.
    def report(logger, count, query_ids, kept:, hit_ids_field:)
      return if count.zero?

      logger.warn("Skipped #{count} ubi_queries record(s) with no #{hit_ids_field} (first: #{query_ids.first(SAMPLE_SIZE).join(", ")})")
      return if kept

      raise ArgumentError, "No ubi_queries record has #{hit_ids_field}. Check dataset_builder.hit_ids_field."
    end
  end
end
