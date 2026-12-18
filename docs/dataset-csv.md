# Modelling dataset CSV

This page explains the dataset that `ltr:aggregate` writes from User Behavior Insights (UBI) queries and events. It describes how to read the file and use its columns for training.

## Glossary

| Term | Meaning |
|---|---|
| Cascade action | A configured action other than `impression`. The loaders read only the events of cascade actions, and the cascade cutoff uses only them. |
| Data split | One of `train`, `val` and `test`. Every row for a `user_query` goes into the same split. |
| Modelling CSV | The gzipped CSV that `ltr:aggregate` writes to `training.modelling_dataset_path` with `.gz` added. It has one row for each document in each query group, and a column for each feature. |
| One-hot column | A `<column>_<value>` column that `ltr:aggregate` makes from a text column, such as `query_type_brand`. It holds 1 for that value and 0 for any other. |
| Query group | All rows that share a `qid`. A group holds the candidate documents for one `user_query` and one value of each `dataset_builder.additional_qid_fields` field. XGBoost builds pairs only inside a group. |

## How the pipeline builds rows

The table shows how the pipeline turns UBI documents into dataset rows. [UBI documents](ubi-documents.md) gives the fields the host app must log.

| Step | Result |
|---|---|
| 1 | The pipeline reads cascade-action events and their query documents. |
| 2 | A document can become a row when its id is in the query's hit ids and it has a non-empty score object. The pipeline computes configured rank and relative-score features across the scored hits of each request. |
| 3 | The pipeline uses the cascade actions to decide which documents were examined. [Labels from behavior](labels-from-behavior.md) explains which rows it keeps and how it labels them. |
| 4 | The pipeline combines rows for the same document and query group. |

## Required columns

Training requires the columns in the table. A missing column raises `Ltr::InvalidDatasetError`.

| Column | Meaning |
|---|---|
| `qid` | The query group id. |
| `label` | The target value for training. A higher value means the document is more relevant. |
| `split` | The data split for the row: `train`, `val` or `test`. |

## Other columns the pipeline writes

The table describes the other columns in the modelling CSV. [Features](features.md) explains how to choose which columns the model uses.

| Column | Meaning |
|---|---|
| `user_query` | The query text with surrounding whitespace removed and letters lowercased. |
| `<doc_id_field>` | The document id. `dataset_builder.doc_id_field` sets the column name and defaults to `doc_id`. |
| `raw_label` | The label before the label transformer. See [Labels from behavior](labels-from-behavior.md). |
| `original_position` | The document's position in the hit ids, counting from 1. |
| `query_length_tokens` | The number of whitespace-separated words in `user_query`. |
| `bm25_fields_matched` | The number of distinct field names with a positive `bm25_` score. The field name is the part after `bm25_` up to the next underscore. |
| Score columns | The scores logged in UBI. See [Search-time features](features.md#search-time-features) and [reserved score names](ubi-documents.md#reserved-score-names). |
| `<action>_count` | The total for a cascade action. See [Feature-store features](features.md#feature-store-features) for how the pipeline calculates the totals. |
| Conversion columns | The ratios named in `dataset_builder.conversion_features`. See [Feature-store features](features.md#feature-store-features). |
| `<feature>_rank`, `<feature>_relative_score` | The configured features that compare a score with other scores in the selected request. See [Rank and relative score](features.md#rank-and-relative-score). |
| `<column>_<value>` | A one-hot column for a text score or an enricher column. See [One-hot columns](features.md#one-hot-columns) and [Dataset enrichers](dataset-enrichers.md#use-text-features). |
| Enricher columns | Columns added by a `dataset_enricher`. See [Dataset enrichers](dataset-enrichers.md). |

Set `dataset_builder.debug_mode` to `true` to keep `impression_count` for analysis. The default is `false`. Do not train on a debug-mode dataset. Its action counts are per query group and document rather than the train-split totals used at inference. A debug-mode dataset also omits conversion features.

This example shows selected columns from a dataset built from made-up queries and events. The `label` and `purchase_conversion` values are rounded to 3 decimal places. The action counts repeat across the queries because they are train-split totals for each document.

| `qid` | `user_query` | `doc_id` | `view_count` | `add_to_cart_count` | `purchase_count` | `bm25_name` | `bm25_brand` | `purchase_conversion` | `label` | `split` |
|---|---|---|---|---|---|---|---|---|---|---|
| 1 | magnesium | prodA | 70 | 48 | 35 | 0.9 | 0.7 | 0.500 | 1.810 | train |
| 1 | magnesium | prodB | 55 | 24 | 12 | 0.6 | 0.4 | 0.218 | 1.681 | train |
| 1 | magnesium | prodC | 35 | 9 | 3 | 0.3 | 0.1 | 0.086 | 1.641 | train |
| 2 | vitamin c | prodA | 70 | 48 | 35 | 0.8 | 0.2 | 0.500 | 1.810 | test |
| 2 | vitamin c | prodB | 55 | 24 | 12 | 0.5 | 0.6 | 0.218 | 1.681 | test |
| 2 | vitamin c | prodC | 35 | 9 | 3 | 0.2 | 0.4 | 0.086 | 1.641 | test |

## Split values

The pipeline assigns each `user_query` to `train`, `val` or `test`. [Data splits](data-splits.md) explains how to set the shares and choose the split each stage reads.

## Reading rules

Set `training.modelling_dataset_path` to a local path or an `s3://bucket/key` URL ending in `.csv`. A relative local path starts at `Ltr.config.root`. See [Config](config.md#training).

The table shows how the gem writes and reads the file.

| Operation | File used |
|---|---|
| Write | `ltr:aggregate` adds `.gz` to the configured path and writes a gzip-compressed CSV. |
| Read | The reader tries the path with `.gz` first. If the local file is missing or S3 returns `NoSuchKey`, it reads the configured path as an uncompressed CSV. |

The first row must be a header. A file with no header raises `Ltr::InvalidDatasetError`. The reader skips blank lines.

The table shows how the reader chooses a column's type from its first 500 data rows.

| Column values | Result |
|---|---|
| The column is named by `dataset_builder.doc_id_field` | The reader keeps it as text, so an id such as `00123` keeps its zeros. |
| Every sampled value is numeric or missing | The reader treats the column as numeric. An empty cell or `NaN` is a missing number. A later non-numeric value raises `Ltr::InvalidDatasetError`. |
| Any sampled value is non-numeric | The reader keeps the column as text. |

Deploy also needs the [serving file](features.md#feature-transforms) that `ltr:aggregate` writes alongside the CSV.
