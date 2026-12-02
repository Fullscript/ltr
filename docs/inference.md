# Inference

Call a trained model to rerank search results. This page owns the request and response formats.

```ruby
# Dispatches to local inference when deploy.local is true, otherwise SageMaker:
Ltr::Inference::Base.call(payload, config)

# Or call a backend directly:
Ltr::Inference::SagemakerClient.call(payload, config)
Ltr::Inference::SagemakerClient.call(payload, nil, "custom-endpoint-name")
Ltr::Inference::LocalReranker.call(payload, config)
```

`config` may be `nil` when you pass a custom endpoint name to `SagemakerClient`.

For a working call against a deployed endpoint, see [Call the endpoint](run-on-aws.md#call-the-endpoint). For the local backend, see [Rerank a search locally](run-locally.md#rerank-a-search).

## Inference request

`Ltr::Inference::Base.call(payload, config, backend_type = nil, **options)` picks the backend.
With no `backend_type`, it uses the local reranker when `deploy.local` is `true`. Otherwise it calls SageMaker.
Pass `"local"` or `"sagemaker"` to choose directly.

The payload for the two backends differs.

| Backend | `payload` |
|---|---|
| `local` | An array of items. |
| `sagemaker` | An object with an `items` array. Other keys are allowed and are passed through. |

`Base.call` options:

| Option | Backend | Meaning |
|---|---|---|
| `custom_model_path:` | `local` | Model file to load instead of `deploy.local_path`. |
| `custom_model_endpoint:` | `sagemaker` | Endpoint name to call instead of `<model.name>-endpoint`. |

`SagemakerClient` accepts a `nil` config when you pass `custom_model_endpoint`. It then uses a 0.5 second open timeout and read timeout. Through `Base.call`, a `nil` config needs the `"sagemaker"` backend type as the third argument, such as `Base.call(payload, nil, "sagemaker", custom_model_endpoint: name)`. Without it, `Base.call` raises `NoMethodError`. You can also call `SagemakerClient` directly.

### Item

```json
{
  "id": "prodA",
  "fields": [
    { "name": "bm25_name", "value": 0.9 },
    { "name": "relevancy", "value": 12.1 },
    { "name": "view_count", "value": 340 }
  ]
}
```

| Field | Type | Rule |
|---|---|---|
| `id` | string or number | Returned as a string in the response. |
| `fields` | array | One object per feature, each with `name` (string) and `value` (number). |

### Local payload

```json
[
  { "id": "prodA", "fields": [ { "name": "bm25_name", "value": 0.9 } ] },
  { "id": "prodB", "fields": [ { "name": "bm25_name", "value": 0.7 } ] }
]
```

### SageMaker payload

```json
{
  "items": [
    { "id": "prodA", "fields": [ { "name": "bm25_name", "value": 0.9 } ] },
    { "id": "prodB", "fields": [ { "name": "bm25_name", "value": 0.7 } ] }
  ]
}
```

The client sends the payload as the JSON request body with content type `application/json`.
A body without an `items` key is rejected by the endpoint with HTTP 400.

The endpoint runs the SageMaker XGBoost container. The container calls `transform_fn` in `code/inference.py` for each request. `transform_fn` returns a 400 response for bad input. Any other error is an HTTP 500, because the container turns every other exception into a 500.

### Rules for fields

- Send raw feature values, such as `bm25_name`. This holds for feature-store features too. Never copy a value from `feature_store.json` or the modelling CSV into `fields`, because both hold transformed values. A host whose feature-store feature has a transform must compute the raw value itself. Both backends transform every value in `fields` with the saved steps. Do not send `_rank` or `_relative_score` values. Both backends compute them across all items in the request, when the model needs them.
- The model decides which features are used and in what order. Fields it does not use do not affect scoring, but a boolean `value` in any field still raises.
- An item with no `fields` key or `"fields": null` is scored as if it had `"fields": []`. Every base feature is then missing and comes from the feature store. Both backends add no `_rank` or `_relative_score` field to that item, so those features are `NaN` for it. An item with `"fields": []` does get them, computed from a score of 0.
- A feature that the model needs and the item lacks, or sends as `null` or `NaN`, is read from the feature store by both backends, with the item id as a string. The store is there when the model was deployed with `feature_store.include_in_deployment: true`. If the item id is not in the store, the value is missing, and XGBoost treats it as missing.
  - The SageMaker endpoint reads the store from `code/feature_store.json` in the model package.
  - The local reranker reads the store from the `feature_store` attribute in the model file. `LocalDeployer` saves it there, so deploy again after the store data changes.
- A missing or `null` score that the model ranks gives `NaN` for `<name>_rank` and `<name>_relative_score` in both backends, and the endpoint scores the item.
- The endpoint answers bad input with HTTP 400 and the reason in the body. Bad input is a body that is not JSON, a content type other than `application/json`, a payload that is not an object, `items` missing or not a list, an item that is not an object or has a missing or `null` `id`, `fields` that is not a list, a field that is not an object or has a `name` that is not a string, and an `Accept` other than `application/json` or `*/*`. A missing `Accept` is read as `application/json`. A `value` that is bad input has its own rows in the table below. A fault in the model or the handler stays HTTP 500.
- The local reranker raises `ArgumentError` for a payload that is not an array. It raises `Ltr::ConfigurationError` when neither `deploy.local` with `deploy.local_path` nor `custom_model_path` is set.
- Both backends return an empty `items` array for an empty request.
- The request is sent as one batch. Ranks and relative scores are computed only among the items in that batch.
- The local reranker adds the computed `_rank` and `_relative_score` fields to your `fields` arrays. It changes the objects you pass in.
- A candidate with no base score, or a `null` one, gets `NaN` in its `_rank` and `_relative_score` fields. The gem never turns the items into JSON, but a host that does must pass `allow_nan: true` to `JSON.generate`. Without it, Ruby raises `JSON::GeneratorError`. The gem loads ActiveSupport's JSON extension. With that extension, `to_json` writes `NaN` as `null` instead of raising.

### How each backend reads a field value

The table shows what the SageMaker endpoint and the local reranker do with each kind of `value` in a field the model uses. A `NaN` or `null` value is missing. XGBoost reads a missing value as missing, so it is neither scored as a number nor rejected. Each backend clamps a value twice, because XGBoost rejects an infinity when it builds the matrix. It clamps once when it reads the request value, before the rank and relative score are computed, and once on the final matrix value after the transform steps. The limit is `FLOAT32_MAX` in `inference.py` and `Ltr::Features::Float32Range::FLOAT32_MAX` in Ruby. Both are 3.4028234663852886e38.

| Value sent | SageMaker endpoint | Local reranker |
|---|---|---|
| A number in the float32 range | Used as it is, then transformed. | Used as it is, then transformed. |
| A numeric string | Becomes a float. | Becomes a float. |
| Text that is not a number, a list or an object | HTTP 400. An empty string or an empty list is rejected even when the field only feeds a `_rank` or `_relative_score` feature. | Raises `ArgumentError` for text and `TypeError` for a list or an object. |
| The text `"inf"` or `"Infinity"` | Clamped to plus or minus `FLOAT32_MAX` and scored. | Raises `ArgumentError`, because `Float` rejects it. |
| The text `"nan"` | Missing, the same as `null`. | Raises `ArgumentError`, because `Float` rejects it. |
| A `NaN` number, which is a bare `NaN` in the JSON body on the endpoint and `Float::NAN` locally | Missing, the same as `null`. It takes the feature store value, or the transformed 0 for a one-hot column. | Missing, the same as `nil`. It takes the feature store value, or the transformed 0 for a one-hot column. |
| An infinity, a number or integer past the float32 range such as `1e39` or `10**400`, and the text `"1e999"` | Clamped to plus or minus `FLOAT32_MAX` and scored. | Clamped to plus or minus `FLOAT32_MAX` and scored. |
| A value that a `z_score` step pushes past the float32 range | Clamped to plus or minus `FLOAT32_MAX` and scored. | Clamped to plus or minus `FLOAT32_MAX` and scored. |
| A boolean, in any field | HTTP 400 with the message `Field <name> of item <id> is a boolean. Send a number.` | Raises `ArgumentError` with the same message. |
| `null`, a field with no `value` key, and a field the item leaves out | Missing. It takes the feature store value, or the transformed 0 for a one-hot column, or else `NaN`. | Missing. It takes the feature store value, or the transformed 0 for a one-hot column, or else `nil`. |

## Inference response

Both backends return the same shape.

```json
{
  "items": [
    { "item": "prodA", "score": 0.81 },
    { "item": "prodB", "score": 0.34 }
  ],
  "took_seconds": 0.0006
}
```

| Field | Type | Meaning |
|---|---|---|
| `items` | array | All request items, sorted by `score` from high to low. Items with equal scores keep the request order. |
| `items[].item` | string | The request `id`, as a string. |
| `items[].score` | number | The model score. Scores are comparable only within one response. They can be negative. |
| `took_seconds` | number | Time spent on scoring inside the backend. It does not include network time. |

`SagemakerClient` returns the endpoint's JSON as a Hash with string keys.
`LocalReranker` returns the same keys as a Hash with string keys.

## Local model cache

`LocalReranker` loads the model once per path and keeps it until `Ltr::Inference::LocalReranker.reset!` is called. It reads the feature transform steps, the one-hot column names and the feature store stored in the model file at the same time and keeps them with the model, so a new model is never scored with an old store. `LocalDeployer` saves the model to a temp file and renames it over `deploy.local_path`, so a reader never sees a half-written model. The host reloads only through `reset!`. After a local deploy, call it in each process, or restart the process. Each process in a multi-process server has its own cache.

Every value in the request is transformed with the saved steps, feature-store features included, so send raw values. A value that either backend reads from the feature store is not transformed, because the store already holds transformed values. A one-hot column that the request leaves out or sends as `null`, and that the store does not have, is treated as a raw `0` and goes through the saved steps. One lock guards every prediction in the process, so threads score one at a time.

## Failures

`SagemakerClient` does not rescue AWS errors. The open and read timeouts are 0.5 seconds unless [`inference.sagemaker`](config.md#inference) sets them. A host should rescue the error and keep the original order.

```ruby
begin
  Ltr::Inference::SagemakerClient.call(payload, config)
rescue Aws::Errors::ServiceError, Seahorse::Client::NetworkingError
  original_items
end
```

This rescue covers the SageMaker backend only.
The local backend raises XGBoost or file errors, not AWS errors.

## Reuse the config

`ConfigLoader.new` reads, runs ERB on and validates the YAML every time. Build it once at boot and pass the same object to each call.
