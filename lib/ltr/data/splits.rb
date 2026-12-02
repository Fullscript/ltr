# frozen_string_literal: true

# Names the train, val and test splits and resolves which split to use for each role.

# Names of the dataset splits and the rules to pick a split for each job.
class Ltr::Data::Splits
  TRAIN = "train"
  VAL = "val"
  TEST = "test"
  NAMES = [TRAIN, VAL, TEST].freeze
  # The split that stands in for a role when the dataset has no rows for its configured split.
  FALLBACK = TEST

  EARLY_STOPPING_ROLE = "early stopping"
  OPTIMIZATION_ROLE = "the optimization objective"
  EVALUATION_ROLE = "evaluation"

  class << self
    # Returns the split names that appear in the dataframe.
    def names_in(df)
      df[:split].uniq.to_a
    end

    # Returns the split used for early stopping. See `resolve`.
    def early_stopping_in(df, config)
      resolve(df, config.early_stopping_split, role: EARLY_STOPPING_ROLE)
    end

    # Returns the split used for the optimization objective. See `resolve`.
    def optimization_in(df, config)
      resolve(df, config.optimization_split, role: OPTIMIZATION_ROLE)
    end

    # Returns the split used for evaluation. See `resolve`.
    def evaluation_in(df, config)
      resolve(df, config.evaluation_split, role: EVALUATION_ROLE)
    end

    # Returns the configured split when the dataframe has rows for it.
    # Otherwise it logs a warning and returns the test split.
    # Raises InvalidDatasetError when the dataframe has no test rows either.
    # The role is only used in the warning and error text.
    def resolve(df, configured, role:)
      available = names_in(df)
      return configured if available.include?(configured)

      unless available.include?(FALLBACK)
        raise Ltr::InvalidDatasetError,
          "Dataset has no '#{configured}' rows for #{role} and no '#{FALLBACK}' rows " \
          "to fall back to (splits present: #{available.sort.join(", ")})"
      end

      logger.warn(
        "Dataset has no '#{configured}' rows, so #{role} falls back to the '#{FALLBACK}' " \
        "split — it is shared with whatever else reads '#{FALLBACK}'. Rebuild the dataset " \
        "with dataset_builder.split_ratios to separate them."
      )
      FALLBACK
    end

    # Raises ArgumentError unless `ratios` is a hash that names exactly train, val and test.
    # Each ratio must be a number from 0 to 1, the ratios must sum to 1, and train must be above 0.
    def validate_ratios!(ratios)
      raise ArgumentError, "must be a hash" unless ratios.is_a?(Hash)

      unless ratios.keys.map(&:to_s).sort == NAMES.sort
        raise ArgumentError, "must name exactly #{NAMES.join(", ")} (got #{ratios.keys.sort.join(", ")})"
      end

      invalid = ratios.reject { |_split, ratio| ratio.is_a?(Numeric) && ratio.between?(0, 1) }
      raise ArgumentError, "must each be numeric and between 0 and 1 (got #{invalid.inspect})" if invalid.any?

      total = ratios.values.sum
      raise ArgumentError, "must sum to 1 (got #{total})" unless (total - 1).abs < 1e-9

      train_ratio = ratios.find { |split, _ratio| split.to_s == TRAIN }.last
      raise ArgumentError, "must give #{TRAIN} a ratio greater than 0" unless train_ratio > 0
    end

    private

      def logger
        Ltr.config.logger
      end
  end
end
