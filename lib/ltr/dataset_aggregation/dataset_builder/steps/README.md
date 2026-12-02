# `lib/ltr/dataset_aggregation/dataset_builder/steps`

The ordered pipeline step classes invoked by `Ltr::DatasetAggregation::DatasetBuilder`, each taking the shared `Context` and transforming the dataset a stage further — from joining raw UBI events through aggregation, labelling, filtering, and the train/val/test split. Everything here lives in the `Ltr::DatasetAggregation::DatasetBuilder::` namespace.

## Files

| File | Purpose |
|---|---|
| `ubi_joiner.rb` | Cleans and normalises UBI queries/events, then joins each event to its parent query. |
| `query_aggregator.rb` | Expands each query into per-document feature rows keyed by a query-group id, capturing scores, position, and action counts. Applies a per-session cascade examination: docs at or above the deepest position with a cascade action (a numerator or denominator in `conversion_rate_targets`, other than `impression`) are credited one `impression_count`; docs below that cutoff are unexamined and dropped pre-aggregation, or kept with `impression_count` 0 when `dataset_builder.cascade_cutoff` is false. |
| `user_query_aggregator.rb` | Collapses duplicate query/document rows, summing `_count` features and keeping the scores of the most recent session, preferring one that examined the doc. |
| `negative_downsampler.rb` | `ruby` engine only, when `negative_downsample_ratio` is set: keeps at most `ceil(ratio × positives)` zero-impression negatives per query group, the ones with the lowest hash rank. The rank hashes the top-level `seed`, the group key and the doc id, through `NegativeRank`. |
| `behavioural_feature_builder.rb` | Aggregates per-document behavioural counts across train-split queries and derives configured conversion-ratio features. Leaves the val and test totals of documents with no train rows in `context.fallback_feature_totals`. |
| `label_creator.rb` | Computes each row's `:raw_label` as a weighted sum of Beta-Binomial smoothed conversion rates (per `conversion_rate_targets`). |
| `dataset_filters.rb` | Removes queries below `min_documents_per_query` and renumbers the kept `qid`s from 1 with no gaps. |
| `split_assigner.rb` | Assigns train/val/test splits at the query level from `dataset_builder.split_ratios`. Returns a `Ltr::Data::RowStore` with a `split` column. Runs before `behavioural_feature_builder.rb`, which reads the split. |
