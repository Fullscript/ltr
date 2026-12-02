# frozen_string_literal: true

# Feature selection strategy that drops features one by one in order of a single importance ranking.

class Ltr::Optimize::FeatureSelection::ImportanceRanked < Ltr::Optimize::FeatureSelection::Strategy
  # Returns the best feature set found. It ranks features by `total_gain` once, using the model trained on all features.
  # Then it drops the last ranked feature each round until `min_features` is reached.
  # It returns the set with the best penalized score. A tie goes to the smaller set.
  # A feature the model never uses counts as zero importance.
  def call(features)
    logger.info("Ranking #{features.size} features by #{IMPORTANCE_TYPE}...")
    sweep(features)
  end

  private

    def next_set(remaining, model)
      @ranking ||= rank(model, remaining)
        .tap { |ranking| logger.info("Feature ranking (most important first): #{ranking}") }

      remaining & @ranking.first(remaining.size - 1)
    end
end
