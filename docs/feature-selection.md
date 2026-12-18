# Feature selection

This page explains how `ltr:optimize` chooses features for a model. It compares the available strategies and shows how the score balances the metric against the number of features.

## Glossary

| Term | Meaning |
|---|---|
| Data split | One of `train`, `val` and `test`. Every row for a `user_query` goes into the same split. |
| Derived search-time feature | A `_rank` or `_relative_score` column that compares a document's score with the other candidates in one search request. `feature_engineering` names the methods, `rank` and `relative_score`. The gem recomputes the columns at inference. |
| Feature | A named number that describes one candidate, such as `bm25_name` or `purchase_count`. For each candidate, the model reads one value for each feature it uses. |
| Feature-store feature | A value that describes the document for every query, such as `purchase_count`. `feature_store.features` lists them. Inference takes the value from the request fields, or from the feature store when the request has none. |
| Hyperparameter | A training setting that the model does not learn from the data, such as `max_depth` or `learning_rate`. The config keeps them under `model.hyperparameters`. `ltr:optimize` searches for better values. |
| XGBoost | The gradient-boosted tree library that trains the model and scores the candidates. The gem uses its `rank:ndcg` objective. |

The full list is in the [glossary](glossary.md).

## Set the candidate features

The table shows the config keys that supply candidate features.

| Key | Default | Candidates |
|---|---|---|
| `optimization.search_time_features` | `[]` | Search-time features to try. |
| `feature_engineering` | `[]` | Derived search-time features made from the features in `optimization.search_time_features`. |
| `optimization.feature_store_features` | `[]` | Feature-store features to try. |

The gem leaves out candidates with no column in the dataset and logs a warning. [Optimization](optimization.md#feature-selection) explains how the candidate lists differ from the lists the model uses.

## Score a feature set

The gem scores each set with `optimization.metric_to_optimize`, which is required. The example config sets `optimization.metric_to_optimize` to `ndcg@12`. Set `optimization.complexity_penalty` to a number that reflects how much metric gain one extra feature must bring. It defaults to 0 and the example config sets it to 0.0001. [Metrics](metrics.md) explains the metric names.

### Calculate the penalized score

The score comes from the trial's metric, the number of features in the set and `optimization.complexity_penalty`.

```math
s = m - n p
```

- $`s`$ is the penalized score.
- $`m`$ is the trial's metric score.
- $`n`$ is the number of features in the set.
- $`p`$ is `optimization.complexity_penalty`.

Each feature subtracts the penalty from the metric. A larger set must gain more metric than its extra features cost in penalties to have a higher penalized score.

## Choose a strategy

Set `optimization.feature_selection.strategy` to one of the values in the table. A missing key defaults to `greedy_backward`. Each strategy trains a model for every feature set it scores. [Optimization](optimization.md#what-a-trial-is) explains the data splits and hyperparameters used for each trial.

| Strategy | How it chooses feature sets | When it stops and what it keeps |
|---|---|---|
| `greedy_backward` | Tries removing each feature from the current set. It keeps the removal with the highest score if that score improves on the current set. | Stops when no removal improves the score or the set reaches `optimization.min_features`. A tie with the current set keeps the larger set. |
| `importance_ranked` | Ranks the features once using the model trained on all candidates. It drops the lowest-ranked remaining feature at each step. | Scores every size down to `optimization.min_features` and keeps the best-scoring set. A tie keeps the smaller set. |
| `rfe` | Uses recursive feature elimination. It ranks the remaining features again after each training and drops the lowest-ranked feature. | Scores every size down to `optimization.min_features` and keeps the best-scoring set. A tie keeps the smaller set. |

`importance_ranked` and `rfe` rank features by XGBoost's [`total_gain`](https://github.com/dmlc/xgboost/blob/v3.4.0/python-package/xgboost/core.py) importance. It adds the gain from every model split that uses a feature. A feature that the model never uses has zero importance. Features with equal importance keep their original order. These two strategies train one set per size. `greedy_backward` uses no importance. It trains and scores every possible single removal in each round.

The examples below use the same made-up dataset with five candidate features: `bm25_name`, `bm25_description`, `price`, `view_count` and `purchase_count`. Each strategy uses `optimization.min_features: 2` and `optimization.complexity_penalty: 0.0001`. Each feature set is scored with `ndcg@5` on `val`. [Optimization](optimization.md#what-gets-written-back) lists the config keys that receive the selected features.

### `greedy_backward`

```mermaid
---
config:
  flowchart:
    wrappingWidth: 480
---
flowchart TD
    A("Start with all candidates") --> B[Train and score the current set]
    B --> C{At or below minimum features?}
    C -- Yes --> H("Keep the current set")
    C -- No --> D[Train and score each single-feature removal]
    D --> E{Any removal improves the score?}
    E -- No, including a tie --> H
    E -- Yes --> F[Choose the highest-scoring removal]
    F --> G[Make that set the current set]
    G --> C

    classDef default fill:#f7f7f7,stroke:#525b66,stroke-width:1.5px,color:#1f2937
    classDef result fill:#dcefe9,stroke:#256a5d,stroke-width:1.5px,color:#113e35
    class H result
```

When removals have the same highest score, `greedy_backward` removes the first of those features in the current set.

The table shows every set tried in the example. Each round compares its single removals with the current set.

| Round | Features | Metric score | Penalized score | Chosen |
|---:|---|---:|---:|---|
| 0 | `bm25_name`, `bm25_description`, `price`, `view_count`, `purchase_count` | 0.9508 | 0.9503 | Start |
| 1 | `bm25_description`, `price`, `view_count`, `purchase_count` | 0.8464 | 0.8460 | — |
| 1 | `bm25_name`, `price`, `view_count`, `purchase_count` | 0.9556 | 0.9552 | — |
| 1 | `bm25_name`, `bm25_description`, `view_count`, `purchase_count` | 0.9682 | 0.9678 | — |
| 1 | `bm25_name`, `bm25_description`, `price`, `purchase_count` | 0.9104 | 0.9100 | — |
| 1 | `bm25_name`, `bm25_description`, `price`, `view_count` | 0.9689 | 0.9685 | Yes |
| 2 | `bm25_description`, `price`, `view_count` | 0.8592 | 0.8589 | — |
| 2 | `bm25_name`, `price`, `view_count` | 0.9556 | 0.9553 | — |
| 2 | `bm25_name`, `bm25_description`, `view_count` | 0.9593 | 0.9590 | — |
| 2 | `bm25_name`, `bm25_description`, `price` | 0.9214 | 0.9211 | — |

`greedy_backward` stops in round 2 and keeps `bm25_name`, `bm25_description`, `price` and `view_count` because no single removal from that set improves its penalized score.

### `importance_ranked`

```mermaid
---
config:
  flowchart:
    wrappingWidth: 480
---
flowchart TD
    A("Start with all candidates") --> B[Train and score the set]
    B --> C[Save it as the best set]
    C --> D{At or below minimum features?}
    D -- Yes --> J("Keep the best set")
    D -- No --> E[Rank candidates using the first model]
    E --> F[Remove the lowest-ranked remaining feature]
    F --> G[Train and score the remaining set]
    G --> H{Score at least as high as best?}
    H -- Yes, including a tie --> I[Save the smaller set as best]
    H -- No --> K{At or below minimum features?}
    I --> K
    K -- Yes --> J
    K -- No --> F

    classDef default fill:#f7f7f7,stroke:#525b66,stroke-width:1.5px,color:#1f2937
    classDef result fill:#dcefe9,stroke:#256a5d,stroke-width:1.5px,color:#113e35
    class J result
```

The table shows every set tried in the example.

| Features | Metric score | Penalized score |
|---|---:|---:|
| `bm25_name`, `bm25_description`, `price`, `view_count`, `purchase_count` | 0.9508 | 0.9503 |
| `bm25_name`, `bm25_description`, `price`, `view_count` | 0.9689 | 0.9685 |
| `bm25_name`, `price`, `view_count` | 0.9556 | 0.9553 |
| `bm25_name`, `view_count` | 0.9708 | 0.9706 |

`importance_ranked` keeps `bm25_name` and `view_count` because that set has the highest penalized score.

### `rfe`

```mermaid
---
config:
  flowchart:
    wrappingWidth: 480
---
flowchart TD
    A("Start with all candidates") --> B[Train and score the set]
    B --> C[Save it as the best set]
    C --> D{At or below minimum features?}
    D -- Yes --> J("Keep the best set")
    D -- No --> E[Rank remaining features using the latest model]
    E --> F[Remove the lowest-ranked feature]
    F --> G[Train and score the remaining set]
    G --> H{Score at least as high as best?}
    H -- Yes, including a tie --> I[Save the smaller set as best]
    H -- No --> D
    I --> D

    classDef default fill:#f7f7f7,stroke:#525b66,stroke-width:1.5px,color:#1f2937
    classDef result fill:#dcefe9,stroke:#256a5d,stroke-width:1.5px,color:#113e35
    class J result
```

The table shows every set tried in the example.

| Features | Metric score | Penalized score |
|---|---:|---:|
| `bm25_name`, `bm25_description`, `price`, `view_count`, `purchase_count` | 0.9508 | 0.9503 |
| `bm25_name`, `bm25_description`, `price`, `view_count` | 0.9689 | 0.9685 |
| `bm25_name`, `price`, `view_count` | 0.9556 | 0.9553 |
| `bm25_name`, `view_count` | 0.9708 | 0.9706 |

`rfe` keeps `bm25_name` and `view_count` because that set has the highest penalized score.
