# `lib/ltr/dataset_aggregation/labels`

This directory transforms labels for training. It takes rows with `:raw_label` and writes a `:label` for each row. `Ltr::DatasetAggregation::DatasetFinalizer` selects the transformer from `label_transformer.class`. The classes live in the `Ltr::DatasetAggregation::` namespace. [Label transformers](../../../../docs/label-transformers.md) and [Labels from behavior](../../../../docs/labels-from-behavior.md) explain the labels.

## Files

| File | Purpose |
|---|---|
| `label_transformer.rb` | Base class that checks for an `Ltr::Data::RowStore` with a `:raw_label` column. It provides helpers to read raw labels and write final labels. `.resolve` looks up the configured transformer class and uses `IdentityLabelTransformer` for a blank name. |
| `per_query_label_transformer.rb` | Base class for transformers that fit labels separately for each `:qid` group. Subclasses validate their settings with `settings_from`. `Ltr::ConfigValidator` calls this hook during config load, before aggregation. The transformer calls it again during transformation. |
| `identity_label_transformer.rb` | Passes raw labels through to `:label` unchanged. |
| `log_plus_one_label_transformer.rb` | Applies `log(1 + x)` to raw labels to compress heavy-tailed distributions. |
| `sqrt_label_transformer.rb` | Applies a square root to non-negative raw labels. Negative labels stay unchanged. |
| `quantile_label_transformer.rb` | Maps positive raw labels into quantile buckets and assigns zero to non-positive labels. Uses 10 quantiles when `dataset_builder.label_quantiles` is unset. Raises `Ltr::ConfigurationError` when a set value is not an integer of at least 3. |
| `per_query_min_max_label_transformer.rb` | Rescales each query's raw labels to `label_transformer.range`, which defaults to `[0, 1]`. |
| `per_query_k_means_label_transformer.rb` | Groups each query's raw labels into ordinal levels using one-dimensional k-means. |
