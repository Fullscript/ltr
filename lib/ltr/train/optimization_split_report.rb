# frozen_string_literal: true

# Compares the evaluation metrics with the metrics on the optimization split.

class Ltr::Train::OptimizationSplitReport
  extend Ltr::Callable

  def initialize(config, df, booster, metrics, evaluation_split)
    @config = config
    @df = df
    @booster = booster
    @metrics = metrics
    @evaluation_split = evaluation_split
  end

  # Scores the model on the optimization split and logs the gap to the evaluation metrics.
  # The gap is the evaluation value minus the optimization value, for metrics in both.
  # Returns the optimization split metrics, or nil with a warning when both splits are the same.
  def call
    optimization_split = Ltr::Data::Splits.optimization_in(df, config)

    return warn_splits_are_identical if evaluation_split == optimization_split

    optimization_split_metrics = Ltr::Train::XgbEvaluator.call(config, booster, df: df, split: optimization_split)
    gaps = metric_gaps(optimization_split_metrics)
    logger.info("Reported '#{evaluation_split}' vs optimized '#{optimization_split}' split: #{gaps.join(", ")}")

    optimization_split_metrics
  end

  private

    attr_reader :config, :df, :booster, :metrics, :evaluation_split

    def warn_splits_are_identical
      logger.warn("Evaluation and optimization both read the '#{evaluation_split}' split, so the reported " \
        "metrics are the ones the optimizer maximized. Rebuild the dataset with " \
        "dataset_builder.split_ratios to separate them.")
      nil
    end

    def metric_gaps(optimization_split_metrics)
      metrics.filter_map do |name, value|
        optimized = optimization_split_metrics[name]
        next if optimized.nil?

        "#{name} #{value} vs #{optimized} (#{(value - optimized).round(4)})"
      end
    end

    def logger
      Ltr.config.logger
    end
end
