# frozen_string_literal: true

# Reads the `deploy.metric` score and the `deploy.minimum_metric_value` threshold that both deploys compare.

class Ltr::Train::DeployMetric
  extend Ltr::Callable

  # Returns the result both deploys give when the score is below the minimum.
  def self.below_threshold_result(deploy_metric)
    {
      deployed: false,
      reason: :below_threshold,
      metric: deploy_metric[:metric_name],
      score: deploy_metric[:score],
      threshold: deploy_metric[:threshold],
    }
  end

  def initialize(config, metrics)
    @config = config
    @metrics = metrics
  end

  # Returns a hash with `metric_name`, `threshold`, `score` and `met` (true when the score is at least the threshold).
  # Raises `StandardError` when the minimum is not numeric, the metric is missing or unknown, or its score is nil.
  def call
    threshold = parse_threshold!
    metric_name = deploy_metric_name!
    score = metric_score!(metric_name)
    { metric_name: metric_name, threshold: threshold, score: score, met: score >= threshold }
  end

  private

    attr_reader :config, :metrics

    def parse_threshold!
      threshold_raw = config.deploy["minimum_metric_value"]
      Float(threshold_raw)
    rescue ArgumentError, TypeError
      raise StandardError, "deploy.minimum_metric_value must be a numeric value (got #{threshold_raw.inspect})"
    end

    def deploy_metric_name!
      metric_name = Ltr::Metrics::MetricScores.normalize_name(config.deploy["metric"])
      return metric_name unless metric_name.blank?

      available = metrics.keys.map(&:to_s).sort
      raise StandardError, "deploy.metric is required. Available metrics: #{available.join(", ")}"
    end

    def metric_score!(metric_name)
      metrics_by_name = metrics.transform_keys(&:to_s)
      unless metrics_by_name.key?(metric_name)
        raise StandardError, "Deploy metric '#{metric_name}' not found. Available: #{metrics_by_name.keys.sort.join(", ")}"
      end

      score = metrics_by_name[metric_name]
      raise StandardError, "Evaluator returned nil for metric '#{metric_name}'." if score.nil?

      score
    end
end
