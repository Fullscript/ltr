# frozen_string_literal: true

module Ltr::DatasetAggregation::SkippedQueries
  class << self
    def report_duplicates(logger, count)
      return if count.zero?

      logger.warn("Skipped #{count} ubi_queries record(s) repeating an already-seen query_id; kept the newest record for each")
    end

    def report_without_scores(logger, count)
      return if count.zero?

      logger.warn("Skipped #{count} ubi_queries record(s) with no `scores`")
    end
  end
end
