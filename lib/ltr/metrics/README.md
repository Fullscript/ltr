# `lib/ltr/metrics`

This directory calculates ranking metrics for training and optimization. It takes predictions and labels and returns scores for the requested metrics. Call `Ltr::Metrics::MetricScores.call` for a set of scores. The classes live in the `Ltr::Metrics::` namespace. The [Metrics](../../../docs/metrics.md) and [Relevance grades](../../../docs/relevance-grades.md) guides explain the calculations.

## Files

| File | Purpose |
|---|---|
| `metrics.rb` | Pure implementations of ranking metrics: NDCG, MAP, MRR, precision, and recall, plus `relevance_threshold` for resolving a percentile to a label value. |
| `metric_scores.rb` | Computes named metrics for predictions and labels. Each name can include an `@k` cutoff. |
