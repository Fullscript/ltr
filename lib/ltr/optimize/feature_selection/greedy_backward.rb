# frozen_string_literal: true

# Feature selection strategy that drops the one feature whose removal helps the score most until none helps.

class Ltr::Optimize::FeatureSelection::GreedyBackward < Ltr::Optimize::FeatureSelection::Strategy
  # Returns the best feature set found. Each round it tries removing every feature.
  # It keeps the best removal only if it raises the penalized score.
  # It skips a removal whose model has non-finite position bias.
  # It stops when no removal helps or the set reaches `min_features`.
  def call(features)
    logger.info("Starting reverse feature selection with #{features.size} features...")

    best, = evaluate_all_features(features)
    logger.info("Initial score with all features - Penalized score: #{best[:score].round(4)}, Raw score: #{best[:raw_score].round(4)}")

    while best[:features].size > min_features
      removal = best_removal(best)
      unless removal
        logger.info("No further improvements found. Stopping feature removal.")
        break
      end

      logger.info("Removed feature: #{removal[:removed]} (Penalized score: #{removal[:score].round(4)}, Raw score: #{removal[:raw_score].round(4)})")
      best = removal
    end

    log_selection(best)
    best[:features]
  end

  private

    def best_removal(best)
      best[:features]
        .filter_map { |feature| evaluate(best[:features] - [feature])&.merge(removed: feature) }
        .select { |result| result[:score] > best[:score] }
        .max_by { |result| result[:score] }
    end
end
