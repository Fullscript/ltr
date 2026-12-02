# `lib/ltr/dataset_aggregation`

The dataset aggregation pipeline loads User Behavior Insights (UBI) queries and events. It builds a labelled training dataset and can add host-app features. It saves the CSV and its [`.serving.json` file](../../../docs/model-files.md#dataset-serving-file). `Ltr::DatasetAggregation::DatasetPipeline.call(config)` is the entry point. Set `dataset_builder.aggregation_engine` to `ruby` or `sqlite` to choose an engine.

| Path | Purpose |
|---|---|
| `dataset_builder/` | The step-by-step dataset builder — its shared `Context` value object and the ordered pipeline `steps/` that turn UBI data into a labelled `Rover::DataFrame`. |
| `labels/` | Label transformers that map raw weighted labels onto the final `:label` scale used for training. |
| `sql/` | The SQL the `sqlite` aggregation engine renders and executes. Not Ruby; not autoloaded. |
| `dataset_pipeline.rb` | Pipeline entry point that orchestrates loading, building, enriching, and saving the dataset and returns an `Ltr::PipelineResult`. Picks the aggregation engine. |
| `ubi_data_loader_base.rb` | The OpenSearch access both loaders share: client, retrying, the `search_after` sort and cursor, date-range/batch-size defaulting, custom filters, and the cascade-action filter on events, which makes `n_events` count the same events in both. |
| `ubi_data_loader.rb` | Loads UBI queries and the cascade-action events from OpenSearch in retrying, date-filtered batches (`ruby` engine). |
| `dataset_builder.rb` | Orchestrates the ordered build steps that turn raw UBI data into a labelled train/test `Rover::DataFrame` (`ruby` engine). |
| `dataset_finalizer.rb` | The tail both engines share: labelling, filtering, feature encoding/transformation and the train/val/test split. |
| `cascade_actions.rb` | Derives the cascade action set and its `*_count` column list from `conversion_rate_targets`. Excludes the default denominator (`impression_count`), which examination assigns rather than any event carrying; orders the columns as `QueryAggregator` emits them. Also builds the warning for UBI scores that share a name with a gem-written column. |
| `negative_rank.rb` | `NegativeRank.for` hashes the seed, a query group's key and a doc id into the rank that picks which negatives to keep under `negative_downsample_ratio`. The `ruby` engine calls it, and the `sqlite` engine registers it as `ltr_negative_rank`. |
| `display_positions.rb` | Maps each scored doc to its 1-based position in the query's hit ids field, the order the page showed. Both engines use it. They call `UbiQueryFields.hit_ids?` first and skip a record without hit ids. |
| `missing_hit_ids.rb` | `report`, the one place that warns with the count and first 10 query IDs of the records skipped for having no hit IDs, and raises `ArgumentError` when no record was kept. Both engines call it. |
| `dropped_events.rb` | `doc_id` reads an event's doc id and treats a blank value as missing. `doc_id_missing?` uses it. `report_missing_doc_id` raises `ArgumentError` when every cascade-action event lacks it. `report_orphan_events` logs how many events were dropped because their query is not in the query set. Both engines call them. |
| `derived_features.rb` | `query_length_tokens`, `scalar_scores` (the scores that are a number, text or a boolean, where `true` becomes 1 and `false` becomes 0, which drops `nil`, hashes and arrays), and `bm25_fields_matched` — distinct bm25 field families with a positive score, the family being the first underscore-delimited segment after the prefix, so `bm25_name_exact` and `bm25_name_stemmed` count once between them. Computed identically by both engines. |
| `sqlite_staging.rb` | The `sqlite` engine's scratch database: run directory, connection, pragmas, staging schema, failure diagnostics, cleanup. |
| `sqlite_ubi_data_loader.rb` | Streams UBI events and queries from OpenSearch straight into the staging database. |
| `sqlite_event_stager.rb` | Pages cascade-action events into `staged_events` and collects their `query_id`s. |
| `sqlite_query_stager.rb` | Pages the queries for those ids into `staged_queries`, guarding against repeated `query_id`s. |
| `ubi_query_fields.rb` | `scores_by_doc`, the one read of a query's `scores` hash, and `qid_field_value`, which returns an additional qid field as text for the qid key. It reads the value through `extract_field_value`, the one lookup of that field. Both engines call `scores_by_doc` and `qid_field_value`. |
| `sqlite_aggregator.rb` | Renders and executes `sql/aggregate.sqlite.sql.erb` statement by statement. |
| `aggregated_sqlite_loader.rb` | Streams the aggregate out of the staging database into an `Ltr::Data::RowStore`. |
| `column_name.rb` | Checks config-derived column names (`ConfigValidator#validate_aggregation!` calls it) and quotes columns and path literals. |
| `dataset_enricher.rb` | Base class for host-app subclasses that left-join features onto the dataset by `dataset_builder.doc_id_field`. Keeps text columns as strings for the pipeline to one-hot encode. |
| `dataset_saver.rb` | Persists the finished dataset as gzipped CSV, locally or to S3, based on the configured path. |

[Aggregation engines](../../../docs/aggregation-engines.md) explains how to choose an engine.
