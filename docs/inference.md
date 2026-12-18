# Inference

This page explains how a host app reranks search results with a trained model. It also explains why a long-running app must call `Ltr::Inference::LocalReranker.reset!` after a retrain.

## Glossary

| Term | Meaning |
|---|---|
| Derived search-time feature | A `_rank` or `_relative_score` column that compares a document's score with the other candidates in one search request. `feature_engineering` names the methods, `rank` and `relative_score`. The gem recomputes the columns at inference. |
| Feature store | A table of feature-store values that deploy ships with the model when `feature_store.include_in_deployment` is `true`. Inference looks up a value in it by feature name and doc id, only when the request fields have no value for that feature. |
| Feature transform | A `log1p`, `sqrt` or `z_score` step that `feature_transformations` applies to a feature column. Inference repeats the same steps on every value in the request fields. |
| Host app | The app that runs the search in OpenSearch, logs it to UBI and calls the gem to rerank the results. |
| Local reranker | `Ltr::Inference::LocalReranker`, the inference backend that scores candidates inside the host app's own process. It loads the model file from `deploy.local_path` by default. |
| Model file | The file that holds the trained model. It also holds the feature list, the feature transform steps and the one-hot column names. XGBoost picks the file format from the extension, so a `.ubj` path gives UBJSON and a `.json` path gives JSON. A local model file can also hold the feature store, in the XGBoost attribute `feature_store`. |
| Model package | The `model.tar.gz` file that the SageMaker deploy uploads to S3. It holds the model file as `xgboost-model.ubj` and the Python scoring code under `code/`. |
| One-hot column | A `<column>_<value>` column that `ltr:aggregate` makes from a text column, such as `query_type_brand`. It holds 1 for that value and 0 for any other. |
| Payload | The data the host app passes to an inference backend to rerank one search. It holds one item for each candidate, as an array for the local reranker or under `items` for the SageMaker endpoint. |
| Request fields | The `fields` list of `{ "name": ..., "value": ... }` pairs that the host app sends with each candidate when it asks the model to rerank. Inference uses a value from them before it looks in the feature store. |
| Rerank | To put the candidates from OpenSearch in a new order. They are sorted by the `score` the model gives each one, highest first. |
| SageMaker endpoint | The AWS SageMaker endpoint that the SageMaker deploy creates, named `<model.name>-endpoint`. `Ltr::Inference::SagemakerClient` sends it the payload and gets the scores back. |
| XGBoost | The gradient-boosted tree library that trains the model and scores the candidates. The gem uses its `rank:ndcg` objective. |

The full list is in the [glossary](glossary.md).

## Call a backend

The table below lists the four ways to call a backend. `payload` is your own payload, and `config` is your `Ltr::ConfigLoader`.

| Call | When to use it |
|---|---|
| `Ltr::Inference::Base.call(payload, config)` | Picks the backend from `deploy.local` in `config`, as the next table shows. |
| `Ltr::Inference::SagemakerClient.call(payload, config)` | Always calls SageMaker, at `<model.name>-endpoint`. |
| `Ltr::Inference::SagemakerClient.call(payload, nil, "my-endpoint")` | Always calls SageMaker, at the endpoint you name. Use it when you have no config. |
| `Ltr::Inference::LocalReranker.call(payload, config)` | Always scores locally, with the model at `deploy.local_path`. It needs `deploy.local: true` in `config`. |

`Ltr::Inference::Base.call(payload, config, backend_type = nil, **options)` picks a backend from `backend_type` and `deploy.local`, as the table below shows. `deploy.local` is shipped as `false`.

| `backend_type` | Backend used | What decides it |
|---|---|---|
| `"local"` | Local reranker | The value you pass |
| `"sagemaker"` | SageMaker endpoint | The value you pass |
| `nil`, or not passed | Local reranker when `deploy.local` is `true`, else SageMaker endpoint | `deploy.local` in `config` |
| Any other value, such as `:local` | None. It raises `ArgumentError`. | The value is not `"local"` or `"sagemaker"`. |

Each backend takes one option, which the table below lists.

| Option | Backend | Meaning |
|---|---|---|
| `custom_model_path:` | Local reranker | The model file to load. It replaces `deploy.local_path`. |
| `custom_model_endpoint:` | SageMaker endpoint | The endpoint to call. It replaces `<model.name>-endpoint`. |

For a working call, see [Call the endpoint](run-on-aws.md#call-the-endpoint) or [Rerank a search](run-locally.md#rerank-a-search).

## Inference request

The two backends take the same items, wrapped differently, as the table below shows.

| Backend | `payload` |
|---|---|
| Local reranker | An array of items. |
| SageMaker endpoint | An object with an `items` array. The endpoint ignores any other keys. |

In the example below, a SageMaker payload holds two made-up products. Each product has three request fields.

```json
{
  "items": [
    {
      "id": "prodA",
      "fields": [
        { "name": "bm25_name", "value": 0.9 },
        { "name": "relevancy", "value": 12.1 },
        { "name": "view_count", "value": 340 }
      ]
    },
    {
      "id": "prodB",
      "fields": [
        { "name": "bm25_name", "value": 0.7 },
        { "name": "relevancy", "value": 8.4 },
        { "name": "view_count", "value": 120 }
      ]
    }
  ]
}
```

`SagemakerClient` sends the payload as the JSON request body with content type `application/json`. The endpoint returns an error for a body that has no `items` key.

Send the whole result list in one call, because the backend computes ranks and relative scores across the items in that call. The response returns each `id` as a string. The model's saved feature list decides which `fields` names the backend reads and in what order, so a name the model does not use does not change the score.

Send the raw base scores, such as `bm25_name`. The backend computes `bm25_name_rank` and `bm25_name_relative_score` from them and replaces any value you send under those names. [Features](features.md) explains how both are computed.

Send every value raw, feature-store features included. Both backends apply the saved [feature transforms](features.md#feature-transforms) to it. Never copy a value from `feature_store.json` or the modelling CSV, because both hold transformed values. A numeric string becomes a float. Both backends count a boolean as 1.0 for `true` and 0.0 for `false`. A string that is not a number in a field the model uses raises. The endpoint answers it with HTTP 400. The local reranker raises `ArgumentError`. The local reranker turns the keys of each field into strings. It adds the computed fields to the `fields` arrays you pass in. Your item hashes change. It leaves boolean values as they are.

## Inference response

Both backends return the same shape, as a Hash with string keys. In the example below, the response holds made-up scores for the two products in the request example.

```json
{
  "items": [
    { "item": "prodA", "score": 0.81 },
    { "item": "prodB", "score": 0.34 }
  ],
  "took_seconds": 0.0123
}
```

The response lists every request item, sorted by `score` from high to low. Items with equal scores keep the request order. An empty request gets an empty `items` array. A `score` can be negative, and scores compare only within one response. `took_seconds` is the time spent scoring inside the backend, in seconds. It leaves out the time to load the model and the network time.

## How a request is scored

Both backends score a request in the same steps, as the diagram below shows.

```mermaid
---
config:
  flowchart:
    wrappingWidth: 480
---
flowchart TB
    A("Request items, with raw scores such as bm25_name") --> B["Compute the _rank and _relative_score features the model uses, across the items in this request"]
    B --> C["Build one row per item, in the model's feature order"]
    C --> D["XGBoost scores each row"]
    D --> E("Response items, sorted by score from high to low")

    classDef default fill:#f7f7f7,stroke:#525b66,stroke-width:1.5px,color:#1f2937
    classDef result fill:#dcefe9,stroke:#256a5d,stroke-width:1.5px,color:#113e35
    class E result
```

### Scoring three items

In the example below, the request holds three made-up products, sent in the order `prodC`, `prodA`, `prodB`. The model is a small one trained for this example. Its feature names are `bm25_name`, `bm25_name_rank`, `bm25_name_relative_score`, `relevancy` and `view_count`. The `_rank` and `_relative_score` values are computed by `Ltr::Features::FeatureEngineering` across the three items.

| Item | `bm25_name` | `relevancy` | `view_count` | `bm25_name_rank` | `bm25_name_relative_score` | Score |
|---|---|---|---|---|---|---|
| `prodC` | 0.5 | 15.0 | 800 | 3 | 0.556 | -1.82 |
| `prodA` | 0.9 | 12.1 | 340 | 1 | 1.0 | 8.55 |
| `prodB` | 0.7 | 8.4 | 120 | 2 | 0.778 | 3.19 |

`prodA` has the highest `bm25_name`, so its rank is 1 and its relative score is 1.0. Each other relative score is that item's `bm25_name` divided by the highest one, such as 0.7 / 0.9 = 0.778 for `prodB`. The model scores each row, and the response lists `prodA`, `prodB` and `prodC`, from the highest score to the lowest.

### Where each feature value comes from

For each feature in a row, the backend uses the first source in the table below that has a value.

| Order | Source | Feature transforms applied |
|---|---|---|
| 1 | The item's request field | Yes |
| 2 | The feature store, looked up by feature name and the item id as a string | No, because the store holds transformed values |
| 3 | A raw `0`, only for a one-hot column | Yes |
| 4 | No source. [XGBoost](https://xgboost.readthedocs.io/) treats the feature as missing. | Not applicable |

A request field that the item leaves out, or sends as `null`, has no value, so the backend moves on to the feature store.

The deployed model holds the feature store only when `feature_store.include_in_deployment` is `true`. The shipped value is `true`. Without the store in the model, send the [feature-store features](features.md#feature-store-features) in `fields` too. The SageMaker endpoint reads the store from `code/feature_store.json` in the model package. The local reranker reads it from the `feature_store` attribute in the model file. Deploy again after the store data changes.

## Local model cache

`LocalReranker` loads each model file once and keeps it in memory until you call `Ltr::Inference::LocalReranker.reset!`. A retrain does not clear the cache. Each process in a multi-process server has its own cache, so call `reset!` in each one or restart it. A train whose `deploy.metric` score is below `deploy.minimum_metric_value` writes no local model file. The file from the last passing run stays in place, so `LocalReranker` keeps scoring with it after a reset. With no earlier file, `LocalReranker` raises an XGBoost error when it loads `deploy.local_path`. Check `result[:local_deployment][:reason]` before you rerank.

## Timeouts, retries and fallback

`SagemakerClient` does not rescue AWS errors. Its open and read timeouts are 0.5 seconds unless [`inference.sagemaker.open_timeout` and `inference.sagemaker.read_timeout`](config.md#inference) set them. With its default `standard` retry mode, the [AWS SDK for Ruby](https://docs.aws.amazon.com/sdk-for-ruby/v3/api/Aws/SageMakerRuntime/Client.html#initialize-instance_method) retries a timed-out call and makes up to 3 attempts. The `AWS_MAX_ATTEMPTS` environment variable changes that number.

Each attempt waits up to the open timeout to connect, and then up to the read timeout for the response. The longest wait before the call raises is the number of attempts times the two timeouts added together. The SDK also waits a short backoff between attempts, which adds to that time.

```math
t_{\max} = n \times (t_{\text{open}} + t_{\text{read}}) = 3 \times (0.5 + 0.5) = 3 \text{ seconds}
```

- $`n`$ is the number of attempts.
- $`t_{\text{open}}`$ is `inference.sagemaker.open_timeout`.
- $`t_{\text{read}}`$ is `inference.sagemaker.read_timeout`.

The example below rescues the error and keeps the original order. `original_items` stands for the items in the order that OpenSearch returned them.

```ruby
begin
  Ltr::Inference::SagemakerClient.call(payload, config)
rescue Aws::Errors::ServiceError, Seahorse::Client::NetworkingError
  original_items
end
```

This rescue covers only the SageMaker endpoint. The local reranker can raise XGBoost errors and file errors, so rescue those too when you use it.
