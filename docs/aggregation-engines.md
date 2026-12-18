# Aggregation engines

Aggregation reads the [UBI](https://docs.opensearch.org/latest/search-plugins/ubi/index/) queries and events that [OpenSearch](https://docs.opensearch.org/latest/) holds. It joins them into one row for each query group and document. The gem has two aggregation engines. The `sqlite` engine keeps the data in an [SQLite](https://www.sqlite.org/) database, so it can handle a pull that does not fit in memory. The gem fills the database and queries it with Structured Query Language (SQL) statements. This page says when to pick `sqlite` and which config keys set it up. It also says how much memory and disk each engine needs. [Labels from behavior](labels-from-behavior.md) explains the aggregation steps.

## Glossary

| Term | Meaning |
|---|---|
| Aggregation engine | The code that joins the UBI queries and events into one row for each query group and document. `dataset_builder.aggregation_engine` picks it, `ruby` (default) or `sqlite`. The `ruby` engine keeps the data in memory. The `sqlite` engine keeps it in a SQLite database. |
| Cascade | The rule that decides which documents a user examined in a session. Every document at or above the deepest position with a cascade action is examined. The documents below it are dropped unless `dataset_builder.cascade_cutoff` is `false`. |
| Cascade action | A configured action other than `impression`. The loaders read only the events of cascade actions, and the cascade cutoff uses only them. |
| Configured action | An action that a `dataset_builder.conversion_rate_targets` entry names as a `numerator` or a `denominator`. The `_count` suffix is left off the name, so `view_count` gives the action `view`. `impression` is a configured action when a rate target names `impression_count`. |
| Hit ids | The list of doc ids that one search showed, in the order the page showed them. The loader reads it from the field that `dataset_builder.hit_ids_field` names, which defaults to `query_response_hit_ids`. A doc's position is its place in that list, counted from 1. |
| OpenSearch | The search engine that runs the search and returns the candidates. It also holds the UBI indices that the dataset pipeline reads. |
| Query group | All rows that share a `qid`. A group holds the candidate documents for one `user_query` and one value of each `dataset_builder.additional_qid_fields` field. XGBoost builds pairs only inside a group. |
| Session | One search by one user, which is one record in the queries index. The docs also call it a query record. |
| SQLite | A database that keeps its data in one file on disk. The `sqlite` aggregation engine uses it through the `sqlite3` gem. |
| Staging folder | The folder `ltr-aggregation-*` that one `sqlite` run makes under `dataset_aggregation.staging_root`. It holds the SQLite database and its temporary files. The run deletes it when it ends or fails. |
| UBI | User Behavior Insights, the query and event logs that the host app writes to OpenSearch. The shipped index names are `ubi_queries` and `ubi_events`. |

## Choose an engine

Use `ruby` while the whole pull fits in the memory of the pipeline host. Use `sqlite` when it does not fit. The table compares what each engine holds.

| What is held | `ruby` (default) | `sqlite` |
|---|---|---|
| Memory while downloading | Every fetched event and query record | One OpenSearch page and the set of query ids seen so far |
| Memory after aggregating | The aggregated rows | The aggregated rows, which load into memory for `DatasetFinalizer` |
| Disk | No working files | The database holds each downloaded cascade-action event and each document that a query record lists in its hit ids with a non-empty score hash. Configured derived scores are stored with each document before cutoff and downsampling. Working tables refer to these document rows without copying their scores. Large sorts write temporary files to the same folder. |
| Extra gem | None | [`sqlite3`](https://rubygems.org/gems/sqlite3), at `~> 2.0` |

The `sqlite` engine keeps the raw events and the per-search rows out of memory, but not the final dataset. It logs `Sqlite aggregation stage <name>: <seconds>s` after each statement it runs, with the seconds rounded to 2 decimals. The last statement of the template, `aggregate_select`, only reads the rows back and logs no line.

## Set the engine

Set `dataset_builder.aggregation_engine: sqlite` and add `gem "sqlite3", "~> 2.0"` to the Gemfile of the host app. A missing gem raises `Ltr::MissingDependencyError` when the run starts. [Config](config.md#dataset_aggregation) has the full table of keys. The table lists the keys that change the engine.

| Key | Default | What it does |
|---|---|---|
| `dataset_builder.aggregation_engine` | `ruby` | Picks the engine. A value other than `ruby` or `sqlite` raises `Ltr::ConfigurationError` when the config loads. |
| `dataset_aggregation.staging_root` | Blank, which uses the system temp folder | The folder where each `sqlite` run makes its staging folder. A relative path is joined to `Ltr.config.root`. Point it at a volume with room for the download. |
| `dataset_aggregation.sqlite.cache_size_mb` | `256` | The SQLite cache size in megabytes. The cache adds to the memory of the `sqlite` engine. |
| `dataset_aggregation.sqlite.page_size` | `8192` | The SQLite page size in bytes. |
| `ubi_data_loader.batch_size` | `100` on `ruby` and `10000` on `sqlite`, when the key is missing. The shipped config sets `10000`. | The size of one OpenSearch page, and the number of query ids in one request for queries. On `sqlite`, one insert transaction holds one page. |

Both engines request the same `_source` fields from OpenSearch. The table lists them. No other config key adds or removes a field.

| Field | Queries | Events | Name comes from |
|---|---|---|---|
| Query id | yes | yes | `dataset_builder.query_id_field`, which defaults to `query_id` |
| Hit ids | yes | no | `dataset_builder.hit_ids_field`, which defaults to `query_response_hit_ids` |
| Each extra query group field | yes | no | `dataset_builder.additional_qid_fields`, which is empty by default |
| `user_query` | yes | no | fixed |
| `query_attributes` | yes | no | fixed |
| `timestamp` | yes | no | fixed |
| `action_name` | no | yes | fixed |
| `event_attributes` | no | yes | fixed |
