# Data contracts

This page lists what each stage of the gem hands to the next stage: who writes each file or document, who reads it, and which config key says where it lives. It follows the doc id and the feature names that must match from the User Behavior Insights (UBI) documents to an inference request. The [UBI documents](ubi-documents.md) page gives the shape and the rules of the UBI query and event documents. The [dataset CSV](dataset-csv.md), the [model files](model-files.md) and the [inference payload](inference.md) each have their own page.

## Glossary

| Term | Meaning |
|---|---|
| Feature store | A table of feature-store values that deploy ships with the model when `feature_store.include_in_deployment` is `true`. Inference looks up a value in it by feature name and doc id, only when the request fields have no value for that feature. |
| Hit ids | The list of doc ids that one search showed, in the order the page showed them. The loader reads it from the field that `dataset_builder.hit_ids_field` names, which defaults to `query_response_hit_ids`. A doc's position is its place in that list, counted from 1. |
| Host app | The app that runs the search in OpenSearch, logs it to UBI and calls the gem to rerank the results. |
| Modelling CSV | The gzipped CSV that `ltr:aggregate` writes to `training.modelling_dataset_path` with `.gz` added. It has one row for each document in each query group, and a column for each feature. |
| Query group | All rows that share a `qid`. A group holds the candidate documents for one `user_query` and one value of each `dataset_builder.additional_qid_fields` field. XGBoost builds pairs only inside a group. |
| Search-time feature | A score the search engine computes for each query and document, such as `bm25_name`. The host logs it in `query_attributes.scores` for training and sends it in the request fields at query time. `search_time_features` lists them. |
| Serving file | The `<modelling_dataset_path without .csv>.serving.json` file that `ltr:aggregate` writes next to the modelling CSV. It holds the feature transform steps and the one-hot column names. Deploy copies both into the model file. |
| SSM | AWS Systems Manager Parameter Store. When `ssm.enabled` is `true`, the optimize pipeline writes its chosen features and hyperparameters there, and the modelling pipeline reads them. |
| UBI | User Behavior Insights, the query and event logs that the host app writes to OpenSearch. The shipped index names are `ubi_queries` and `ubi_events`. |

The full list is in the [glossary](glossary.md).

## What passes between the stages

The table shows each file or document that one stage writes and a later stage reads.

| Contract | Written by | Read by | Where | Detail |
|---|---|---|---|---|
| User Behavior Insights query documents | Host app (`Ltr::Ubi.query`) | Dataset pipeline | Index `ubi_data_loader.index.queries` (shipped `ubi_queries`) | [UBI query documents](ubi-documents.md#query-documents) |
| User Behavior Insights event documents | Host app (`Ltr::Ubi.event`) | Dataset pipeline | Index `ubi_data_loader.index.events` (shipped `ubi_events`) | [UBI event documents](ubi-documents.md#event-documents) |
| Modelling dataset CSV | Dataset pipeline | Optimize and modelling pipelines, feature store build | `training.modelling_dataset_path` with `.gz` added, local or S3 | [Modelling dataset CSV](dataset-csv.md) |
| Dataset serving file | Dataset pipeline | Local and [SageMaker](https://docs.aws.amazon.com/sagemaker/) deploys | `training.modelling_dataset_path` with `.csv` replaced by `.serving.json`, local or S3 | [Dataset serving file](model-files.md#dataset-serving-file) |
| Features and hyperparameters | Optimize pipeline | Modelling pipeline and deployment | The config file, and SSM when `ssm.enabled` is `true` | [Optimization](optimization.md) |
| Model file | Modelling pipeline | Local reranker or SageMaker endpoint | `deploy.local_path`, or `model.tar.gz` in `deploy.sagemaker_bucket` | [Model and feature store files](model-files.md) |
| `features.json` | Modelling pipeline, on every SageMaker deploy | SageMaker endpoint | `code/` inside `model.tar.gz` | [Model and feature store files](model-files.md) |
| Feature store | Modelling pipeline, on a deploy with `feature_store.include_in_deployment: true` | Local reranker or SageMaker endpoint | The `feature_store` attribute of the local model file, or `code/feature_store.json` inside `model.tar.gz` | [Model and feature store files](model-files.md) |
| Inference request | Host app | Local reranker or SageMaker endpoint | The `payload` of `Ltr::Inference::Base.call` | [Inference](inference.md) |

## Names that must match

The host app writes each doc id and score name into the UBI documents at search time. The diagram below is an example that follows one doc, `prodA`, to a request on the SageMaker endpoint. The values are made up, and `view_count` in the CSV is the doc's total over the train-split searches.

```mermaid
---
config:
  flowchart:
    wrappingWidth: 480
---
flowchart LR
    subgraph LOG["Logged at search time"]
        direction TB
        Q("<b>UBI query document</b><br>scores of prodA:<br>bm25_name 0.9")
        E("<b>UBI event document</b><br>event_attributes.doc_id: prodA<br>action_name: view")
    end
    subgraph TRAIN["Built by the dataset pipeline"]
        direction TB
        R("<b>Dataset CSV row</b><br>doc_id: prodA<br>bm25_name: 0.9<br>view_count: 340")
    end
    subgraph DEPLOY["Built by deploy"]
        direction TB
        FS("<b>Feature store JSON</b><br>view_count of prodA: 340.0")
    end
    subgraph SEND["Sent at query time"]
        direction TB
        H("<b>Host app request</b><br>id: prodA<br>bm25_name: 0.9")
    end
    EP("<b>SageMaker endpoint</b><br>bm25_name from the request<br>view_count from the feature store")

    LOG --> R
    R --> FS
    H --> EP
    FS --> EP

    classDef logged fill:#e8f0fe,stroke:#3b5bdb,stroke-width:1.5px,color:#1b2a5c
    classDef built fill:#e6f4ea,stroke:#2b8a3e,stroke-width:1.5px,color:#14391f
    classDef sent fill:#fdf2e3,stroke:#d9730d,stroke-width:1.5px,color:#4a2a07
    classDef endpoint fill:#eceff1,stroke:#455a64,stroke-width:2px,color:#1c262b
    class Q,E logged
    class R,FS built
    class H sent
    class EP endpoint
    style LOG fill:#f5f8ff,stroke:#3b5bdb,stroke-width:1px,color:#1b2a5c
    style TRAIN fill:#f4faf6,stroke:#2b8a3e,stroke-width:1px,color:#14391f
    style DEPLOY fill:#f4faf6,stroke:#2b8a3e,stroke-width:1px,color:#14391f
    style SEND fill:#fffaf2,stroke:#d9730d,stroke-width:1px,color:#4a2a07
```

The table shows where each name sits at each stage. `<doc_id_field>` is the value of `dataset_builder.doc_id_field`, which defaults to `doc_id`.

| Stage | Document id | Search-time feature, such as `bm25_name` | Behavior feature, such as `view_count` |
|---|---|---|---|
| User Behavior Insights query document | A key in `query_attributes.scores`, and an entry in the hit ids | A key in that doc's score object | None |
| User Behavior Insights event document | `event_attributes.<doc_id_field>` | None | `action_name: view` |
| Dataset CSV | The `<doc_id_field>` column | A column of the same name | The `view_count` column |
| Feature store file | The inner key | None | The outer key |
| Inference request | The item `id` | `fields[].name` | Can be left out when the model was deployed with the feature store. Otherwise send it in `fields`. |
