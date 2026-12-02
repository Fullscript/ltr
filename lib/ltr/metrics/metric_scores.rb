# frozen_string_literal: true

# Calculates a set of ranking metrics for one list of predictions and labels.

class Ltr::Metrics::MetricScores
  extend Ltr::Callable

  # Metric name to the lambda that scores it. The names `validate_spec!` accepts are these keys.
  SCORERS = {
    "ndcg" => ->(ranked, ideal, k:, order:, min_relevance_grade:, exp_gain:) { Ltr::Metrics::Metrics.ndcg_score(ranked, ideal, k:, exp_gain:) },
    "map" => ->(ranked, ideal, k:, order:, min_relevance_grade:, exp_gain:) { Ltr::Metrics::Metrics.map_score(ranked, ideal, min_relevance_grade:, k:, order:) },
    "mrr" => ->(ranked, ideal, k:, order:, min_relevance_grade:, exp_gain:) { Ltr::Metrics::Metrics.mrr_score(ranked, ideal, min_relevance_grade:, k:, order:) },
    "precision" => ->(ranked, ideal, k:, order:, min_relevance_grade:, exp_gain:) { Ltr::Metrics::Metrics.precision_score(ranked, ideal, min_relevance_grade:, k:, order:) },
    "recall" => ->(ranked, ideal, k:, order:, min_relevance_grade:, exp_gain:) { Ltr::Metrics::Metrics.recall_score(ranked, ideal, min_relevance_grade:, k:, order:) },
  }.freeze
  SPEC_PATTERN = /\A(?:#{SCORERS.keys.join("|")})(?:@[1-9]\d*)?\z/i

  # Raises `Ltr::ConfigurationError` naming `label` unless `spec` is a metric name from `SCORERS` with an optional `@` and a cutoff of at least 1.
  def self.validate_spec!(spec, label)
    return if spec.is_a?(String) && SPEC_PATTERN.match?(spec)

    raise Ltr::ConfigurationError,
      "#{label} must be one of #{SCORERS.keys.join(", ")}, optionally followed by @ and a cutoff of at least 1 (got #{spec.inspect})"
  end

  def self.normalize_name(spec)
    spec.to_s.downcase
  end

  def initialize(preds, labels, metrics, min_relevance_grade: 1, ndcg_exp_gain: false)
    @preds = preds
    @labels = labels
    @metrics = metrics
    @min_relevance_grade = min_relevance_grade
    @ndcg_exp_gain = ndcg_exp_gain
  end

  # Returns a hash of metric spec to score, rounded to 4 places.
  # A spec is a name with an optional cutoff, such as `ndcg@10`. Without a cutoff it uses every item.
  # The case of the name does not matter. The keys are lowercase.
  # A name not in `SCORERS` raises `ArgumentError`.
  def call
    order = Ltr::Metrics::Metrics.descending_indices(preds)

    metrics.each_with_object({}) do |metric_spec, results|
      results[self.class.normalize_name(metric_spec)] = calculate_metric(metric_spec, preds, labels, order)
    end
  end

  private

    attr_reader :preds, :labels, :metrics, :min_relevance_grade, :ndcg_exp_gain

    def calculate_metric(metric_spec, ranked, ideal, order)
      metric, k = parse_metric(metric_spec)

      scorer = SCORERS.fetch(metric) { raise ArgumentError, "unsupported metric #{metric_spec.inspect}" }

      scorer.call(ranked, ideal, k:, order:, min_relevance_grade:, exp_gain: ndcg_exp_gain).round(4)
    end

    def parse_metric(metric)
      metric, k = metric.split("@")
      k = k ? k.to_i : labels.size
      [metric.downcase, k]
    end
end
