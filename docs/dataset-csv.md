# Modelling dataset CSV

The columns, split values and reading rules of the file the dataset pipeline writes. For the UBI documents that feed it, see [UBI documents](ubi-documents.md).

The dataset pipeline writes this file. Training, evaluation, optimization, and feature store deployment read it.
One row is one document for one query group. If several query records share a group, their rows for the same doc are merged. Counts are summed. The scores come from the session that examined the doc. If several sessions examined it, the most recent one wins. The sqlite engine orders by `impression_count`, then `timestamp`. The ruby engine uses `max_by` on the same two values.

### Required columns

| Column | Type | Meaning |
|---|---|---|
| `qid` | integer | Query group id. One id per distinct combination of lowercased `user_query` and `additional_qid_fields`. The ids start at 1 and have no gaps. |
| `label` | number | Relevance grade of the row. Higher is more relevant. |
| `split` | string | One of `train`, `val`, `test`. |

A file without all three columns raises `Ltr::InvalidDatasetError`.

### Other columns the pipeline writes

| Column | Meaning |
|---|---|
| `user_query` | The lowercased query text. |
| `<doc_id_field>` | The doc id. The column name is `dataset_builder.doc_id_field`. |
| `raw_label` | The label before the label transformer ran. |
| `original_position` | 1-based display position. |
| `query_length_tokens` | Count of whitespace-separated words in `user_query`. |
| `bm25_fields_matched` | Number of distinct `bm25_` field names with a score above 0. The suffix after `bm25_` up to the next underscore names the field. |
| One column per score name | Taken from the `scores` objects in the query documents. |
| `<action>_count` | Per-doc action total. Present for each cascade action. |
| Conversion columns | One per entry in `dataset_builder.conversion_features`, for example `cart_conversion`. |
| `<feature>_rank`, `<feature>_relative_score` | Per-query features. Built for `relevancy` and every `bm25_` score, except `bm25_fields_matched`. Only the methods in `feature_engineering` are built. |
| `<column>_<value>` | One-hot columns. They replace each column whose values are all text, other than `user_query`, `qid` and the doc id. A column that mixes text with numbers raises `Ltr::InvalidDatasetError`. |
| Enricher columns | Any columns your `dataset_enricher` class adds. A text column is replaced by `<column>_<value>` flags of 0 and 1, like the one-hot columns above. |

`impression_count` is removed from the final file unless `dataset_builder.debug_mode` is `true`.
Do not train on a `debug_mode` file.

### How the pipeline builds rows

The pipeline builds rows from the UBI query documents and joins the UBI event documents to them. The rules the host app must follow are in [UBI documents](ubi-documents.md#query-documents).

- `original_position` is the 1-based index of the doc in the hit ids. A doc listed twice keeps its first position.
- A doc gets a row only when it is in the hit ids and has a non-empty score object. A hit id with no scores still takes its position, so the positions of later docs do not shift.
- An event joins the query document with the same `query_id`. It counts only when that document has a `user_query` and the event's doc is in the hit ids with a non-empty score object. A query document with no events gives no rows.
- Each cascade action, as [UBI event documents](ubi-documents.md#event-documents) defines it, gets a column named `<action>_count`. The action `add_to_cart` makes the column `add_to_cart_count`. An action that is not a cascade action gets no column.

### Split values

- `train`, `val` and `test` are the only split names. Queries are assigned at the query group level, so one group never spans two splits.
- Sizes come from `dataset_builder.split_ratios`. The three keys must sum to 1, and `train` must be above 0.
- Each consumer reads one split. Early stopping reads `training.early_stopping_split` (default `test`). Evaluation reads `evaluation.split` (default `test`). Optimization reads `optimization.split` (default `val`).
- If the configured split has no rows, the consumer falls back to `test` and logs a warning. If `test` has no rows either, it raises `Ltr::InvalidDatasetError`.

### Feature columns

- The model features are `optimized_features` when it is set. `ltr:optimize` writes it. Otherwise they are `search_time_features`, then the derived names from `feature_engineering`, then `feature_store.features`. Duplicates are removed.
- Derived names are `<feature>_<method>` for each search time feature that qualifies and each method in `feature_engineering`. The methods are `rank` and `relative_score`.
- When SSM is enabled, the feature list comes from SSM instead.
- Features missing from the CSV are logged and skipped. If none remain, training raises `ArgumentError`.
- Feature columns must be numeric. Text columns are not features.

### Reading rules

- The path is `training.modelling_dataset_path`. It may be a local path or an `s3://bucket/key` URL. A relative local path starts at `Ltr.config.root`. See [Config](config.md#training).
- The path in the config ends in `.csv`. The pipeline always writes `<path>.gz`, which is the gzip-compressed CSV.
- The reader looks for `<path>.gz` first. If it is not there, it reads `<path>`.
- Deploy also needs the [`.serving.json` file](model-files.md#dataset-serving-file) that aggregation writes next to the CSV.
- The first row is the header. Blank lines are skipped. A file with no header raises `Ltr::InvalidDatasetError`.
- A column is numeric if its first 500 data rows all parse as numbers or are missing. Any other column stays text.
- The `dataset_builder.doc_id_field` column always stays text, even when every value is digits. An id such as `00123` keeps its zeros.
- A numeric column is an integer column until a value has a decimal point or is missing. Then it becomes a float column.
- An empty cell and the text `NaN` both load as NaN in a numeric column.
- If a numeric column holds a non-number after row 500, the reader raises `Ltr::InvalidDatasetError`.
