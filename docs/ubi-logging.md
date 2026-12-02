# Logging UBI documents

This page shows how a host app logs each search with `Ltr::Ubi.query` and each user action with `Ltr::Ubi.event`, so the dataset pipeline can build training rows from them. [UBI documents](ubi-documents.md) gives the rules the pipeline applies when it reads them.

## Glossary

| Term | Meaning |
|---|---|
| Cascade | The rule that decides which documents a user examined in a session. Every document at or above the deepest position with a cascade action is examined. The documents below it are dropped unless `dataset_builder.cascade_cutoff` is `false`. |
| Cascade action | A configured action other than `impression`. The loaders read only the events of cascade actions, and the cascade cutoff uses only them. |
| Config loader | An `Ltr::ConfigLoader`, the object that holds the pipeline config. It reads the base YAML file, merges an optional override file on top, runs ERB and checks the values. |
| Configured action | An action that a `dataset_builder.conversion_rate_targets` entry names as a `numerator` or a `denominator`. The `_count` suffix is left off the name, so `view_count` gives the action `view`. `impression` is a configured action when a rate target names `impression_count`. |
| Hit ids | The list of doc ids that one search showed, in the order the page showed them. The loader reads it from the field that `dataset_builder.hit_ids_field` names, which defaults to `query_response_hit_ids`. A doc's position is its place in that list, counted from 1. |
| Host app | The app that runs the search in OpenSearch, logs it to UBI and calls the gem to rerank the results. |
| Impression | One session in which the cascade marks a document as examined. A document gets at most one impression per session. |
| OpenSearch | The search engine that runs the search and returns the candidates. It also holds the UBI indices that the dataset pipeline reads. |
| Pipeline | One of the three entry points: dataset, optimize and modelling. None of them calls another. |
| Shipped | The value in `lib/ltr/configuration/example_config.yml`. It can differ from the value the code uses when the key is missing. |
| UBI | User Behavior Insights, the query and event logs that the host app writes to OpenSearch. The shipped index names are `ubi_queries` and `ubi_events`. |

## Before you log

`Ltr::Ubi.query` and `Ltr::Ubi.event` take the model's `Ltr::ConfigLoader` as `config:` on each call. The loader's `dataset_builder` settings name keys in each document, and the model's pipeline reads those keys back by the same names. A host with more than one model must pass the loader of the model that will train on those searches, which [Host integration](host-integration.md#build-the-loader-for-ltrubi) shows how to build. Neither method writes to OpenSearch. Each returns a Hash that you index with your own client. [Required field types](ubi-documents.md#required-field-types) names the index for each document and shows how to create the indices. Both methods are part of the [public API](public-api.md#ubi-logging).

## Log a search and an action

Call `Ltr::Ubi.query` once for each search that shows results. Call `Ltr::Ubi.event` once for each action a user takes on one of those results, with the same `query_id`. The pipeline joins each event to its search by that id.

In the example below, a made-up search for `vitamin c` shows the documents `prodA` and `prodB`, and the user views `prodA`.

```ruby
config = Ltr::ConfigLoader.new(base_config_path: "config/ltr.yml")

Ltr::Ubi.query(
  config: config,
  query_id: "q1",
  user_query: "vitamin c",
  timestamp: Time.utc(2025, 4, 30, 0, 28),
  scores: { "prodA" => { "bm25_name" => 0.90 }, "prodB" => { "bm25_name" => 0.70 } },
  hit_ids: ["prodA", "prodB"]
)

Ltr::Ubi.event(
  config: config,
  query_id: "q1",
  action_name: "view",
  doc_id: "prodA",
  timestamp: "2025-04-30T00:31:00-04:00"
)
```

When `config/ltr.yml` has the `dataset_builder` field names of the shipped `example_config.yml`, the two calls return these Hashes. They are shown here as the JSON you index.

Query document:

```json
{
  "query_id": "q1",
  "user_query": "vitamin c",
  "timestamp": "2025-04-30T00:28:00Z",
  "query_attributes": {
    "scores": { "prodA": { "bm25_name": 0.9 }, "prodB": { "bm25_name": 0.7 } }
  },
  "query_response_hit_ids": ["prodA", "prodB"]
}
```

Event document:

```json
{
  "query_id": "q1",
  "action_name": "view",
  "event_attributes": { "doc_id": "prodA" },
  "timestamp": "2025-04-30T04:31:00Z"
}
```

## Mapping each argument to a key

The table lists each argument and the key it is saved under in the returned Hash. `config:` is left out, because it is not saved. Three of the key names come from `dataset_builder` settings, and [Renaming the keys](#renaming-the-keys) shows how to change them.

| Argument | Method | Key in the returned Hash |
|---|---|---|
| `query_id:` | Both | `dataset_builder.query_id_field`, which defaults to `query_id` |
| `timestamp:` | Both | `timestamp`, as a UTC ISO8601 string |
| `user_query:` | `Ltr::Ubi.query` | `user_query` |
| `scores:` | `Ltr::Ubi.query` | `query_attributes.scores`, a Hash of document id to a Hash of score name to score |
| `hit_ids:` | `Ltr::Ubi.query` | `dataset_builder.hit_ids_field`, which defaults to `query_response_hit_ids` |
| `application:`, `client_id:`, `query_response_id:` | `Ltr::Ubi.query` | The same names. A `nil` argument adds no key. The pipelines read these keys only when `dataset_builder.additional_qid_fields`, which defaults to `[]`, names them. |
| `action_name:` | `Ltr::Ubi.event` | `action_name` |
| `doc_id:` | `Ltr::Ubi.event` | `event_attributes.<doc_id_field>`, which defaults to `doc_id` |

## Renaming the keys

Three keys take their names from `dataset_builder` settings: `query_id_field`, `hit_ids_field` and `doc_id_field`. The table above gives their defaults. All the other keys have fixed names.

```yaml
dataset_builder:
  query_id_field: "search_id"
  hit_ids_field: "shown_product_ids"
  doc_id_field: "product_id"
```

Renaming a key changes only the key in the returned Hash. The keyword arguments keep their names: `query_id:`, `hit_ids:` and `doc_id:`.

## Timestamps

Both methods turn `timestamp` into a UTC ISO8601 string, such as `2025-04-30T04:31:00Z`. The string keeps whole seconds and drops any fraction. The table shows how each method reads each kind of value.

| Value you pass | What the method does |
|---|---|
| A `Time`, `DateTime` or `ActiveSupport::TimeWithZone` | Converts it to UTC. |
| A `Date` | Uses midnight UTC on that day. |
| An ISO8601 string with an offset | Converts it to UTC. |
| An ISO8601 string without an offset | Reads it in the time zone of the Ruby process (`TZ`), not the Rails `Time.zone`, then converts it to UTC. |
| `nil`, a date-only string such as `"2025-04-30"`, any other string, or any other type | Raises `ArgumentError`. |

The method converts a copy. The `Time` you pass keeps its own zone.

## Which action names to send

The pipeline names a count column after each `action_name` with `_count` added, so `view` becomes `view_count`. The loader reads only the events of cascade actions. A cascade action is a configured action other than `impression`. [`dataset_builder.conversion_rate_targets`](config.md#dataset_builderconversion_rate_targets) has no default, and the shipped targets use `view_count`, `add_to_cart_count` and `purchase_count`, so send `view`, `add_to_cart` and `purchase`.

Don't log `impression` events. The pipeline counts impressions itself from the hit ids and the deepest result with a cascade action, as [Cascade impressions](labels-from-behavior.md#cascade-impressions) explains. [Event documents](ubi-documents.md#event-documents) gives the rules for the events the loader reads.
