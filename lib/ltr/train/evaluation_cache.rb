# frozen_string_literal: true

# Scores a model on one split with per-query ranking metrics and caches the split data.

class Ltr::Train::EvaluationCache
  # Builds a cache that scores one metric on one split.
  def self.for_metric(df, config:, metric:, split:, split_cache: nil)
    new(df, split: split, config: config, metrics_list: [metric], split_cache: split_cache)
  end

  # `metrics_list` defaults to `evaluation.metrics` in the config.
  # `evaluation.min_relevance_grade` wins when set. Otherwise `evaluation.min_relevance_percentile` is turned into a grade from this split's labels.
  # Raises `ArgumentError` when there are no metrics, no grade or percentile, or no rows in the split.
  def initialize(df, split:, config: nil, metrics_list: nil, split_cache: nil)
    evaluation = config.evaluation if config&.respond_to?(:evaluation)
    @metrics_list = metrics_list || evaluation&.[]("metrics")
    raise ArgumentError, "metrics_list is required" if @metrics_list.nil?

    @split = split
    @df_split = (split_cache || Ltr::Data::SplitCache.new(df)).sorted(split)
    raise ArgumentError, "Split '#{split}' has no rows to evaluate" if @df_split.empty?

    @qids = @df_split[:qid].to_a
    @y_true = @df_split[:label].to_a

    @min_relevance_grade = resolve_min_relevance(
      evaluation&.[]("min_relevance_grade"),
      evaluation&.[]("min_relevance_percentile")
    )
  end

  # Predicts with the model and averages the per-query metrics over all queries. Every query counts the same.
  # Returns a hash of metric spec to value, rounded to 4 places.
  # It reuses the DMatrix when called again with the same `features`.
  def evaluate(model, features)
    preds = Ltr::Train::XgbTrainer.predict(model, dmatrix_for(features))

    grouped = Ltr::Data::Dataframe.group_by_qid(@qids, preds, @y_true)
    exp_gain = ndcg_exp_gain(model)
    per_query_metrics = grouped.map do |pred, label|
      Ltr::Metrics::MetricScores.call(
        pred,
        label,
        @metrics_list,
        min_relevance_grade: @min_relevance_grade,
        ndcg_exp_gain: exp_gain
      )
    end

    aggregate_metrics(per_query_metrics)
  end

  # Returns the value of one metric from `evaluate`.
  # Raises `KeyError` when `metric_name` is not one of the cache's metrics.
  def evaluate_metric(model, features, metric_name)
    evaluate(model, features).fetch(Ltr::Metrics::MetricScores.normalize_name(metric_name))
  end

  private

    def ndcg_exp_gain(model)
      JSON.parse(model.save_config).dig("learner", "objective", "lambdarank_param", "ndcg_exp_gain") != "0"
    end

    def resolve_min_relevance(grade, percentile)
      return grade unless grade.nil?

      if percentile.nil?
        raise ArgumentError, "min_relevance_grade or min_relevance_percentile is required"
      end

      threshold = Ltr::Metrics::Metrics.relevance_threshold(@y_true, percentile)
      relevant_share = @y_true.count { |label| label >= threshold }.fdiv(@y_true.length)
      logger.info(
        "Resolved min_relevance_percentile #{percentile} to a label threshold of #{threshold} " \
        "(#{(relevant_share * 100).round(2)}% of #{@y_true.length} #{@split} documents relevant)"
      )

      threshold
    end

    def dmatrix_for(features)
      return @dmatrix if @dmatrix_features == features

      @dmatrix_features = features.dup
      @dmatrix = XGBoost::DMatrix.new(@df_split[features])
    end

    def aggregate_metrics(per_query_metric_scores)
      metric_sums = per_query_metric_scores.each_with_object(Hash.new(0.0)) do |per_query_metrics, metric_accumulator|
        per_query_metrics.each { |metric_name, metric_value| metric_accumulator[metric_name] += metric_value }
      end

      num_queries = per_query_metric_scores.size
      metric_sums.transform_values { |sum| sum.fdiv(num_queries).round(4) }
    end

    def logger
      Ltr.config.logger
    end
end
