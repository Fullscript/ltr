# `lib/ltr/dataset_aggregation/labels`

Label transformers that `Ltr::DatasetAggregation::DatasetFinalizer` uses to turn each row's `:raw_label` into the `:label` the model trains on. The `label_transformer` config entry picks the class. Every class here is in the `Ltr::DatasetAggregation::` namespace.

[Label transformers](../../../../docs/label-transformers.md) and [Labels from behavior](../../../../docs/labels-from-behavior.md) explain the labels.

## Files

| File | Purpose |
|---|---|
| `label_transformer.rb` | Base class that checks for a non-empty `Ltr::Data::RowStore` with a `:raw_label` column. It provides helpers to read raw labels and write final labels. `.resolve` looks up the configured transformer class and uses `IdentityLabelTransformer` for a blank name. |
| `per_query_label_transformer.rb` | Base class for transformers fitted separately on each `:qid` group: requires `:qid`, groups the rows, and calls `query_labels(values)` once per query. Subclasses validate their settings in `settings_from(label_transformer)`, which `ConfigValidator` also calls at config load. |
| `identity_label_transformer.rb` | Passes raw labels through to `:label` unchanged. |
| `log_plus_one_label_transformer.rb` | Applies `log(1 + x)` to raw labels to compress heavy-tailed distributions. |
| `sqrt_label_transformer.rb` | Applies a square root to raw labels to dampen very large values (the default transformer). |
| `quantile_label_transformer.rb` | Maps positive raw labels into configured quantile buckets, producing a bounded ordinal scale. `label_quantiles_from(dataset_builder)` reads `label_quantiles` and raises `Ltr::ConfigurationError` below 3. `ConfigValidator` also calls it at config load. |
| `per_query_min_max_label_transformer.rb` | Rescales each query's raw labels to `range` (`[low, high]`, default `[0, 1]`), like scikit-learn's `MinMaxScaler(feature_range=...)`. |
| `per_query_k_means_label_transformer.rb` | Bins each query's raw labels into `groups` ordinal labels with a 1D k-means fitted per `:qid`, mirroring scikit-learn's `KBinsDiscretizer(strategy="kmeans")`. |
