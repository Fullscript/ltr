# `lib/ltr/metrics`

Ranking evaluation metrics within the `Ltr::Metrics` namespace, used to score model predictions during training and optimization. Provides pure metric implementations plus a helper that computes a named set of metrics with optional `@k` cutoffs.

The [Metrics](../../../docs/metrics.md) guide has the formulas, the NDCG gain function, and the edge cases. [Relevance grades](../../../docs/relevance-grades.md) explains how a relevance percentile becomes a grade.

## Files

| File | Purpose |
|---|---|
| `metrics.rb` | Pure implementations of ranking metrics: NDCG, MAP, MRR, precision, and recall, plus `relevance_threshold` for resolving a percentile to a label value. |
| `metric_scores.rb` | Computes a set of named metrics (e.g. `ndcg@5`, `map@10`) for given predictions and labels, parsing each metric's optional `@k` cutoff. |
