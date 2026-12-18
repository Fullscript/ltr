# `lib/ltr/dataset_aggregation`

This directory builds a modelling dataset from User Behavior Insights (UBI) queries and events. It reads UBI data and config and saves a labelled CSV and its [`.serving.json` file](../../../docs/features.md#feature-transforms). Call `Ltr::DatasetAggregation::DatasetPipeline.call(config)` to run it. The classes live in the `Ltr::DatasetAggregation::` namespace. Set `dataset_builder.aggregation_engine` to `ruby` or `sqlite` to choose an engine.

| Path | Purpose |
|---|---|
| `dataset_builder/` | The step-by-step dataset builder — its shared `Context` value object and the ordered pipeline `steps/` that turn UBI data into a labelled `Rover::DataFrame`. |
| `labels/` | Label transformers that map raw weighted labels onto the final `:label` scale used for training. |
| `sql/` | SQL templates for the `sqlite` aggregation engine. The engine drops the query matching index after computing the cutoff. `agg_examined` and `agg_latest` carry the `staged_queries` row ID so that only `staged_queries` holds score text. |
| `dataset_pipeline.rb` | Loads UBI data and builds the dataset with the chosen engine. Then it runs the optional host `dataset_enricher` and saves the dataset. Returns an `Ltr::PipelineResult`. |
| `ubi_data_loader_base.rb` | Provides shared OpenSearch access and filters for both UBI loaders. Filters events to cascade actions. |
| `ubi_data_loader.rb` | Loads UBI queries and the cascade-action events from OpenSearch in retrying, date-filtered batches (`ruby` engine). |
| `dataset_builder.rb` | Runs the `ruby` engine's build steps to turn UBI data into a labelled `Rover::DataFrame`. Each row is assigned to one of the `train`, `val` and `test` splits. |
| `dataset_finalizer.rb` | The tail both engines share: the check for no rows, the warning for an action that never occurred, the fixed column order, labelling, filtering, feature encoding/transformation and the train/val/test split. |
| `cascade_actions.rb` | Derives cascade actions and their `*_count` columns from `conversion_rate_targets`. Excludes the default denominator `impression_count` because examination assigns it and no event carries it. Builds warnings for absent actions and conflicting score names. |
| `negative_rank.rb` | `NegativeRank.for` hashes the seed, a query group's key and a doc id into the rank that picks which negatives to keep under `negative_downsample_ratio`. The `ruby` engine calls it, and the `sqlite` engine registers it as `ltr_negative_rank`. |
| `display_positions.rb` | Maps each scored doc to its 1-based position in the query's hit ids field, the order the page showed. Both engines use it. They call `UbiQueryFields.hit_ids?` first and skip a record without hit ids. |
| `skipped_queries.rb` | `report_duplicates` and `report_without_scores`, which log the count of the records skipped for repeating a query ID or having no `scores`. Both engines call them. |
| `missing_hit_ids.rb` | Reports query records without hit IDs. Raises `ArgumentError` when no record was kept. |
| `dropped_events.rb` | Reads event document IDs and reports events without matching queries. Raises `ArgumentError` when at least one cascade-action event exists and every one of them lacks a document ID. Document IDs on other events do not prevent the error. |
| `derived_features.rb` | Computes query length and score columns for both engines. Counts distinct `bm25_` families with a positive score. A family is the first segment after `bm25_`, so `bm25_name_exact` and `bm25_name_stemmed` count once. `scalar_scores` keeps numbers, text and booleans, with `true` as 1 and `false` as 0. It drops `nil`, hashes and arrays. |
| `request_scores.rb` | Computes rank and relative-score features from the scores in one request for both engines. |
| `sqlite_staging.rb` | Creates and cleans up the `sqlite` engine's temporary staging database. |
| `sqlite_ubi_data_loader.rb` | Streams UBI events and queries from OpenSearch straight into the staging database. |
| `sqlite_event_stager.rb` | Pages cascade-action events into `staged_events` and collects their `query_id`s. |
| `sqlite_query_stager.rb` | Pages the queries for those ids into `staged_queries`, guarding against repeated `query_id`s. |
| `ubi_query_fields.rb` | Reads and validates query scores and extracts additional query group fields for both engines. |
| `sqlite_aggregator.rb` | Renders and executes `sql/aggregate.sqlite.sql.erb` statement by statement. |
| `aggregated_sqlite_loader.rb` | Streams the aggregate into an `Ltr::Data::RowStore`. It reads the winning scores from `staged_queries` by row ID. |
| `column_name.rb` | Checks config-derived column names (`ConfigValidator#validate_aggregation!` calls it) and quotes columns and path literals. |
| `dataset_enricher.rb` | Base class for host-app subclasses that left-join features onto the dataset by `dataset_builder.doc_id_field`. Keeps text columns as strings for the pipeline to one-hot encode. |
| `dataset_saver.rb` | Persists the finished dataset as gzipped CSV, locally or to S3, based on the configured path. |

[Aggregation engines](../../../docs/aggregation-engines.md) explains how to choose an engine.
