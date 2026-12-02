# frozen_string_literal: true

# Keeps the requested features that exist in the dataset and fails when none do.

module Ltr::Train::Utils
  class << self
    # Returns the requested features that are columns in the dataframe. Missing ones are dropped and logged at `warn`.
    # Raises `ArgumentError` when none are columns. `mode` only labels the log and the error.
    def filter_features(df, features, mode)
      logger.info("Filtering features for #{mode}. Requested features: #{features.length}")

      available_columns = df.vectors.keys.map(&:to_s)
      missing_features = features.map(&:to_s) - available_columns

      unless missing_features.empty?
        logger.warn("Missing features in dataset: #{missing_features.join(", ")}. These features will be excluded for #{mode}.")
      end

      available_features = features.select { |feature| available_columns.include?(feature.to_s) }
      logger.info("Feature filtering completed for #{mode}. Available features: #{available_features.length}")

      if available_features.empty?
        raise ArgumentError, "No valid features found in dataset. Missing features: #{features.join(", ")} for #{mode}"
      end

      available_features
    end

    private

      def logger
        Ltr.config.logger
      end
  end
end
