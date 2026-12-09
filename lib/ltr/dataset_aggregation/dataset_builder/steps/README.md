# `lib/ltr/dataset_aggregation/dataset_builder/steps`

This directory holds the steps that build a modelling dataset. The steps take User Behavior Insights (UBI) data and shared config and produce labelled rows. Each row is assigned to one of the `train`, `val` and `test` splits. `Ltr::DatasetAggregation::DatasetBuilder` and `Ltr::DatasetAggregation::DatasetFinalizer` run the steps. The classes live in the `Ltr::DatasetAggregation::DatasetBuilder::` namespace.

## Files

| File | Purpose |
|---|---|
| `ubi_joiner.rb` | Cleans and normalises UBI queries/events, then joins each event to its parent query. |
| `query_aggregator.rb` | Builds document rows with scores and action counts for each query. A cascade action is a numerator or denominator in `dataset_builder.conversion_rate_targets` other than `impression`. Documents at or above the last displayed document with a cascade action get an `impression_count` of 1. Documents below it are dropped unless `dataset_builder.cascade_cutoff` is `false`. When it is `false`, they stay with an `impression_count` of 0. A query with no matching cascade action adds no rows in either case. |
| `user_query_aggregator.rb` | Collapses duplicate query/document rows, summing `_count` features and keeping the scores of the most recent session, preferring one that examined the doc. |
| `negative_downsampler.rb` | Keeps at most `ceil(ratio × positives)` zero-impression rows per query group when `dataset_builder.negative_downsample_ratio` is set. Here `ratio` is that setting and `positives` counts the rows with impressions, not the rows with positive labels. It keeps the rows with the lowest `NegativeRank` hash rank. Only the `ruby` engine uses this step. |
| `behavioural_feature_builder.rb` | Aggregates per-document behavioural counts across train-split queries and derives configured conversion-ratio features. Leaves the val and test totals of documents with no train rows in `context.fallback_feature_totals`. |
| `label_creator.rb` | Computes each row's `:raw_label` as a weighted sum of Beta-Binomial smoothed conversion rates (per `conversion_rate_targets`). |
| `dataset_filters.rb` | Removes queries below `min_documents_per_query` and renumbers the kept `qid`s from 1 with no gaps. |
| `split_assigner.rb` | Assigns train/val/test splits at the query level from `dataset_builder.split_ratios`. Returns a `Ltr::Data::RowStore` with a `split` column. Runs before `behavioural_feature_builder.rb`, which reads the split. |
