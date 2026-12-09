# UBI documents

This page gives the contract for the [User Behavior Insights](https://docs.opensearch.org/latest/search-plugins/ubi/index/) (UBI) query and event documents that the dataset pipeline reads from OpenSearch. It covers the two indices and their mappings, which documents the loader reads, and the rule the pipeline applies to each field. [Logging UBI documents](ubi-logging.md) shows how `Ltr::Ubi` writes them.

## Glossary

| Term | Meaning |
|---|---|
| Cascade action | A configured action other than `impression`. The loaders read only the events of cascade actions, and the cascade cutoff uses only them. |
| Configured action | An action that a `dataset_builder.conversion_rate_targets` entry names as a `numerator` or a `denominator`. The `_count` suffix is left off the name, so `view_count` gives the action `view`. `impression` is a configured action when a rate target names `impression_count`. |
| Hit ids | The list of doc ids that one search showed, in the order the page showed them. The loader reads it from the field that `dataset_builder.hit_ids_field` names, which defaults to `query_response_hit_ids`. A doc's position is its place in that list, counted from 1. |

## Required field types

The pipeline reads queries from the index that `ubi_data_loader.index.queries` names, and events from the index that `ubi_data_loader.index.events` names. The shipped names are `ubi_queries` and `ubi_events`. The table shows the four fields whose type matters in the mapping.

| Field | Type | What breaks without it |
|---|---|---|
| `<query_id_field>` | `keyword` | The key that `dataset_builder.query_id_field` names, `query_id` by default. The loader looks up queries with a `terms` query on it. A `text` field splits ids at hyphens. |
| `timestamp` | `date` | The loader filters and sorts on it. |
| `action_name` | `keyword` | The loader filters events with a `terms` query on it. A `text` field splits an action such as `add-to-cart` into tokens, so no event of that action matches. |
| `query_attributes` | `object` with `enabled: false` | Every doc id in `scores` becomes a new field. OpenSearch stops at 1000 fields and rejects the documents. |

[Create the UBI indices](run-locally.md#create-the-ubi-indices) has the commands that create both indices with these mappings.

## Which documents the pipeline reads

The loader reads events first, then the queries that those events name. The table shows the steps in order.

| Step | What the loader does |
|---|---|
| 1 | It searches the events index for events whose `timestamp` falls in a window of whole UTC days. The window starts at `00:00:00Z` on the day `ubi_data_loader.max_days_ago` days before the current UTC date. It ends at `23:59:59Z` on the current UTC date. |
| 2 | In the same search, it keeps only events whose `action_name` is a cascade action. It never loads `impression` events. The gem sets `impression_count` itself: 1 for a doc at or above the deepest cascade action in the search, 0 below it. |
| 3 | It keeps the newest `ubi_data_loader.n_events` of those events. The search sorts on `timestamp`, newest first. |
| 4 | It reads the query documents whose `query_id` matches one of those events. It does not filter queries by date. |

`ubi_data_loader.max_days_ago` and `ubi_data_loader.n_events` have no default, so the loader raises when one is missing. `ubi_data_loader.n_events` must be above 0. The shipped file sets `ubi_data_loader.max_days_ago` to `30` and `ubi_data_loader.n_events` to `10000`.

## Query documents

`Ltr::Ubi.query` builds a document, but it does not write to OpenSearch, so you index the returned Hash yourself.

| Field | Type | Required | Rule |
|---|---|---|---|
| `query_id` | string | yes | The key that events join on. `dataset_builder.query_id_field` sets the key name and defaults to `query_id`. The pipeline drops a record with a missing or blank value. |
| `user_query` | string | yes | The pipeline trims and lowercases it, and drops a record with a missing or blank value. |
| `timestamp` | ISO8601 string | yes | `Ltr::Ubi.query` writes it as a UTC ISO8601 string. The loader does not filter queries by date. |
| `query_attributes.scores` | object | yes | The keys are doc ids. Each value holds the scores for that doc, keyed by score name, with a number as each score. A text score is kept. A `true` score becomes 1 and a `false` score becomes 0. A score of `nil`, a hash or an array is left out. For example: `{"prodA": {"bm25_name": 0.9}}`. Both engines drop a record with no `query_attributes`, or with no `scores` hash in it, and log `` Skipped <n> ubi_queries record(s) with no `scores` ``. A `query_attributes` or `scores` that is present and not a hash raises `Ltr::InvalidDatasetError`. |
| `query_response_hit_ids` | array of strings | yes | The hit ids. `dataset_builder.hit_ids_field` sets the key name and defaults to `query_response_hit_ids`. Both engines skip a record with no hit ids or an empty array. |
| `application`, `client_id`, `query_response_id` | string | no | The dataset pipeline reads them only when `dataset_builder.additional_qid_fields` names them. |

[How the pipeline builds rows](dataset-csv.md#how-the-pipeline-builds-rows) explains how the hit ids and scores become rows.

### Additional rules for query documents

- Give each search its own `query_id`. When records repeat a `query_id`, both engines keep only the newest one, and the events of that `query_id` count once. Both log `Skipped <n> ubi_queries record(s) repeating an already-seen query_id; kept the newest record for each`. If the newest record has no hit ids, the `query_id` gives no rows.
- Once per run, the pipeline logs one warning for the query records it skipped because they have no hit ids. The warning says how many records it skipped and lists the query ids of the first 10, for example `Skipped 3 ubi_queries record(s) with no query_response_hit_ids (first: q1, q2, q3)`. If no record is left, the run stops with an `ArgumentError`, because `dataset_builder.hit_ids_field` is probably wrong.
- A query group holds the searches that share one `qid`. By default, two searches are in the same group when their `user_query` is the same. `dataset_builder.additional_qid_fields` lists more fields that must also match. For example, with `[market]`, "magnesium" searched in `US` and "magnesium" searched in `CA` are two different groups. It defaults to `[]`. Each field is read from the top level of the document, or else from the first doc's score object. The values compare as text, so `1` and `"1"` are one value. See [Config](config.md#dataset_builder).

### Reserved score names

A reserved name is the name of a column that the gem writes into each row itself. The reserved names are `impression_count`, the `<action>_count` column of each cascade action, the `dataset_builder.doc_id_field` name, `qid`, `user_query`, `timestamp`, `original_position`, `query_length_tokens` and `bm25_fields_matched`.

Both engines leave out a score with a reserved name and keep the gem's value. Each run logs one warning that names the scores left out. The warning covers a score that is a number, text or a boolean. A `nil`, hash or array score is left out as a feature anyway, so it gets no warning.

## Event documents

`Ltr::Ubi.event` builds a document, and you index the returned Hash yourself.

| Field | Type | Required | Rule |
|---|---|---|---|
| `query_id` | string | yes | Must match the `query_id` of a query document. `dataset_builder.query_id_field` sets the key name, as it does in query documents. The pipeline drops an event with a blank value. It also drops an event whose query id is not in the query set, and logs how many. |
| `action_name` | string | yes | The user action, such as `view`, `add_to_cart` or `purchase`. The loader reads only events of cascade actions. The pipeline drops an event with a blank value. |
| `event_attributes.<doc_id_field>` | string | yes | The doc that the action applies to. `dataset_builder.doc_id_field` sets the key name and defaults to `doc_id`. The pipeline drops an event with a blank value. If no cascade action event has a doc id under this key, the run raises `ArgumentError`. The message names that key. |
| `timestamp` | ISO8601 string | yes | The loader filters and sorts on it. [Which documents the pipeline reads](#which-documents-the-pipeline-reads) gives the window and the event count. The key name is always `timestamp`. |
