# Aggregation engines

This page explains when to pick the `sqlite` aggregation engine over the default `ruby` one, which config keys set it up, and what both engines give. It also covers what a failed `sqlite` run logs, and how much memory and disk each engine needs.

Aggregation joins the [UBI](https://docs.opensearch.org/latest/search-plugins/ubi/index/) (User Behavior Insights) queries and events from [OpenSearch](https://docs.opensearch.org/latest/) into one row per query group and document. A query group is the set of searches that share a `user_query` and the `dataset_builder.additional_qid_fields` values. Each group gets one `qid`. Both engines number the groups from 1 with no gaps, in the order of each group's first row. Later, `DatasetFilters` drops the groups below `min_documents_per_query` and numbers the kept groups from 1 again, with no gaps, in the same order. A cascade action is an action that `dataset_builder.conversion_rate_targets` names as a numerator or a denominator, such as `add_to_cart`. Both engines hand their rows to `DatasetFinalizer`, so labelling, feature encoding and the data split run the same code. [Labels from behavior](labels-from-behavior.md) explains the aggregation steps.

## Choose an engine

| | `ruby` (default) | `sqlite` |
|---|---|---|
| Held in memory | Every fetched event and search record | One OpenSearch page, then the aggregated rows |
| Disk | None | The downloaded rows and working tables, under `dataset_aggregation.staging_root` |
| Extra gem | None | `gem "sqlite3", "~> 2.0"` |
| `ubi_data_loader.batch_size` default | `100` | `10000` |

Use `ruby` while the pull fits in the pipeline host's RAM. Switch to `sqlite` when it no longer fits.

## Set the engine

Set `dataset_builder.aggregation_engine`, which defaults to `ruby`, to `sqlite`, and add `gem "sqlite3", "~> 2.0"` to the host app's Gemfile. Any other value raises `Ltr::ConfigurationError` at config load. A missing gem raises `Ltr::MissingDependencyError` when the run starts. [Config](config.md#dataset_aggregation) has the defaults for the keys below.

| Key | Effect on the `sqlite` engine |
|---|---|
| `dataset_aggregation.staging_root` | The folder where each run makes its `ltr-aggregation-*` scratch folder for the database. Blank uses the system temp folder. Point it at a volume with room for the download. |
| `dataset_aggregation.sqlite.cache_size_mb`, `dataset_aggregation.sqlite.page_size` | SQLite's cache, `256` MB, and page size, `8192` bytes. The cache adds to the engine's memory. |
| `ubi_data_loader.batch_size` | The OpenSearch page size, the rows per insert transaction, and the query ids per queries request. |

Both engines request the same `_source` fields, and no config key changes them. Queries: the query id field, `user_query`, `query_attributes`, `timestamp`, the hit ids field and each `additional_qid_fields` name. Events: the query id field, `action_name` and `event_attributes`.

When `ubi_queries` holds two records with one `query_id`, both engines keep only the first one the search returns, which is the newest. That record wins even when it is then skipped for having no hit ids. The older record is not used, and it counts as a repeat. The `sqlite` engine logs `Skipped <n> ubi_queries record(s) repeating an already-staged query_id`. The `ruby` engine logs `Skipped <n> ubi_queries record(s) repeating an already-seen query_id`.

Both engines skip a query record whose hit ids are missing or empty. Both log one line, `Skipped <n> ubi_queries record(s) with no <hit_ids_field> (first: <query_id>, ...)`, that names the first 10 query ids. When every record lacks hit ids, both raise `ArgumentError`.

The doc id check counts only the cascade-action events each engine loaded. When none of them has `event_attributes.<doc_id_field>`, both engines raise `ArgumentError` with the field name.

## Checking the column names from config

Each `additional_qid_fields` name and each cascade action's `<action>_count` column becomes a column name. The check runs before the download. The table lists each rule and an example name that breaks it.

| Rule | Names it applies to | Example that raises |
|---|---|---|
| Matches `[a-z_][a-z0-9_]*` | Each `additional_qid_fields` name and each `<action>_count` column | `Market`, `add-to-cart_count` |
| Is not a reserved name (the error lists them) | Each `additional_qid_fields` name and each `<action>_count` column | `qid`, `doc_id`, `rn`, `events` |
| Is a string | Each `additional_qid_fields` name | `7`, `:market` |
| Is not listed twice | Each `additional_qid_fields` name | `market`, listed two times |
| Does not equal an `<action>_count` column | Each `additional_qid_fields` name | `view_count`, when `view` is a cascade action |

A name that breaks a rule raises `Ltr::ConfigurationError` that names the setting. The bare action name is not checked, so an action named `qid` is fine. The SQL double-quotes each config-derived column, so an SQL keyword such as `order` is a usable name.

Both engines compare values as text. A query id matches an event's query id when their text is the same, so an Integer `7` in one index joins the String `"7"` in the other. The `additional_qid_fields` values `1` and `"1"` are one value, so those queries share a `qid`.

A document score is kept when it is a number, text or a boolean. A `true` score becomes 1 and a `false` score becomes 0, the same numbers a host sends to serving. So a `true` `bm25_*` score counts in `bm25_fields_matched` and a `false` one does not. A `nil`, hash or array score is left out, so it makes no column and does not count in `bm25_fields_matched`. Text scores stay as features, which one-hot encoding turns into columns.

## What both engines give

With the same config and data, both engines produce the same rows, the same `qid` numbers and the same labels. They also keep the same negatives under `dataset_builder.negative_downsample_ratio`. Both engines give string doc ids, even when the event attribute holds a number.

With `dataset_builder.negative_downsample_ratio` set, both engines rank each negative with `Ltr::DatasetAggregation::NegativeRank`. The `ruby` engine calls it in Ruby. The `sqlite` engine registers the same function as `ltr_negative_rank`. Each group keeps the negatives with the lowest rank.

## When a `sqlite` run fails

A failure at any point deletes the run's folder and its database, then raises the original error. Ctrl-C deletes them too. The engine has no retry or resume, and keeps nothing for inspection. Fix the cause and rerun the pipeline.

Before deleting the folder, the engine logs one error line that starts `Sqlite aggregation failed --`. It then lists the `phase`, the `error`, the row `counts` per table, the `database` size and the `deleted` path. `phase` is `download`, `aggregation`, `aggregate_load` or `finalize`. When an SQL statement failed, the line ends with that statement.

| Error | What to do |
|---|---|
| `Ltr::MissingDependencyError` | Add `gem "sqlite3", "~> 2.0"` to the Gemfile. |
| `Ltr::ConfigurationError: dataset_builder.conversion_rate_targets must be a non-empty array` | Add a rate target that names an action. |
| `ArgumentError: UBI events cannot be empty` or `UBI queries cannot be empty` | Check the rate targets' action names against the events index, then the date range. |
| `ArgumentError: No ubi_queries record has <field>. Check dataset_builder.hit_ids_field.` | Set `dataset_builder.hit_ids_field` to the field with the page's ordered hit ids. |
| `ArgumentError: None of the <n> events has event_attributes.<field>.` | Set `dataset_builder.doc_id_field` to the event attribute that holds the doc id. |
| `SQLite3::FullException`, or `Ltr::SqliteError` with `database or disk is full` | Point `staging_root` at a larger volume, or shorten the date range. |
| `Ltr::SqliteError: Sqlite aggregation failed at stage <name>` | Read SQLite's message and the failing statement in the log line. The stage is the `-- STATEMENT: <name>` block in `lib/ltr/dataset_aggregation/sql/aggregate.sqlite.sql.erb`. |

## Memory and disk

- **Memory.** While downloading, the `sqlite` engine holds one OpenSearch page and the set of query ids it has seen. The aggregated rows then load into memory for `DatasetFinalizer`, as on the `ruby` engine. So `sqlite` keeps the raw events and per-search rows out of RAM, but not the final dataset.
- **Disk.** The database holds every downloaded cascade-action event, and one row per scored document that each search showed. It also holds the working tables. Large sorts write temporary files to the same folder.
- **Time.** The log has one line for each SQL statement except the last one, `aggregate_select`, `Sqlite aggregation stage <name>: <seconds>s`.
