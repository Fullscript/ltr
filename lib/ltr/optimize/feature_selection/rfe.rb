# frozen_string_literal: true

# Feature selection strategy that retrains and drops the least important feature each round.

class Ltr::Optimize::FeatureSelection::Rfe < Ltr::Optimize::FeatureSelection::Strategy
  # Returns the best feature set found. Each round it drops the feature that the latest model ranks last by `total_gain`.
  # It stops at `min_features` and returns the set with the best penalized score. A tie goes to the smaller set.
  # A feature the model never uses counts as zero importance.
  def call(features)
    logger.info("Starting recursive feature elimination with #{features.size} features...")
    sweep(features)
  end

  private

    def next_set(remaining, model)
      dropped = rank(model, remaining).last
      logger.info("Dropping #{dropped} (#{remaining.size - 1} left)")

      remaining - [dropped]
    end
end
