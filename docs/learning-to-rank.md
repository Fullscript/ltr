# Learning to rank

The gem trains an XGBoost LambdaMART model that reorders the products OpenSearch returns for a search. This page gives the main ideas: what the model does, how rows are grouped into queries, what the model optimizes, which metric the gem uses to judge it, and why the work runs as three pipelines. The pages assume you know the basics of learning to rank (LTR) and gradient-boosted trees.

## Glossary

| Term | Meaning |
|---|---|
| BM25 | A text match score that OpenSearch computes for one field of a document, such as `bm25_name` for the product name. The host app logs it and sends it as a search-time feature. |
| Candidate | One document that OpenSearch returned for a search. The model gives each candidate a `score`. |
| DCG, IDCG | Discounted Cumulative Gain adds up each document's gain times `1 / log2(rank + 1)`. IDCG is the DCG of the best possible (or Ideal) order for the query. |
| Host app | The app that runs the search in OpenSearch, logs it to UBI and calls the gem to rerank the results. |
| `label` | The target value for training the model. |
| LambdaMART | The pairwise ranking method behind the XGBoost `rank:ndcg` objective. |
| NDCG | Normalized DCG, which is DCG divided by IDCG. It runs from 0 to 1. |
| `qid` | The id of one query group. The gem numbers the kept groups from 1 with no gaps, after `min_documents_per_query` drops the small ones. |
| Query group | All rows that share a `qid`. A group holds the candidate documents for one `user_query` and one value of each `dataset_builder.additional_qid_fields` field. XGBoost builds pairs only inside a group. |
| SSM | AWS Systems Manager Parameter Store. When `ssm.enabled` is `true`, the optimize pipeline writes its chosen features and hyperparameters there, and the modelling pipeline reads them. |
| UBI | User Behavior Insights, the query and event logs that the host app writes to OpenSearch. The shipped index names are `ubi_queries` and `ubi_events`. |
| XGBoost | The gradient-boosted tree library that trains the model and scores the candidates. The gem uses its `rank:ndcg` objective. |

The full list is in the [glossary](glossary.md).

## What the model does

OpenSearch does the retrieval, and the gem only reorders what OpenSearch returns. The host app sends the candidates and their features to the model. The features include a BM25 score for each searched field of the product document, such as `bm25_name`. The model returns one `score` per candidate, and the candidates are sorted by that score, highest first.

In the example below, OpenSearch returns three made-up candidates for one search, and the model reorders them.

```mermaid
---
config:
  flowchart:
    wrappingWidth: 480
---
flowchart LR
    A["OpenSearch candidates<br>rank 1: Magnesium glycinate<br>rank 2: Vitamin D3<br>rank 3: Fish oil"] -->|"features"| B["LTR model"]
    B -->|"scores"| C("Reranked list<br>rank 1: Vitamin D3<br>rank 2: Fish oil<br>rank 3: Magnesium glycinate")

    classDef default fill:#f7f7f7,stroke:#525b66,stroke-width:1.5px,color:#1f2937
    classDef external fill:#cbd2d9,stroke:#465462,stroke-width:1.5px,color:#17212b
    classDef result fill:#dcefe9,stroke:#256a5d,stroke-width:1.5px,color:#113e35
    class A external
    class C result
```

The table gives made-up scores for the same three candidates.

| Product | BM25 score from OpenSearch | Model `score` | Rank before | Rank after |
|---|---|---|---|---|
| Magnesium glycinate | 12.4 | 0.31 | 1 | 3 |
| Vitamin D3 | 11.9 | 0.78 | 2 | 1 |
| Fish oil | 10.2 | 0.55 | 3 | 2 |

The model puts Vitamin D3 first even though its BM25 score is lower. Its features look more like the products that users engaged with in the training data. [Features](features.md) lists the kinds of feature, and [Labels from behavior](labels-from-behavior.md) explains how user events become labels.

## Query groups (`qid`)

Each row in the dataset is one document for one query. Its `qid` says which query that is, so all rows that share a `qid` are ranked against each other. `QueryAggregator` gives each distinct `user_query`, plus any fields in `dataset_builder.additional_qid_fields`, its own `qid`. The default for `additional_qid_fields` is empty ([Config](config.md#dataset_builder)), and the shipped config does not set it. With the default, sessions that ran the same query text share one group.

In the example below, a small dataset holds two queries with made-up labels.

| `qid` | `user_query` | Product | `label` |
|---|---|---|---|
| 1 | magnesium | Magnesium glycinate | 0.9 |
| 1 | magnesium | Magnesium citrate | 0.4 |
| 1 | magnesium | Zinc | 0.1 |
| 2 | vitamin d | Vitamin D3 | 0.8 |
| 2 | vitamin d | Vitamin D3 with K2 | 0.5 |
| 2 | vitamin d | Fish oil | 0.2 |

Before training, `Ltr::Data::Dataframe.dmatrix_from_dataframe` sorts each split by `qid` and passes XGBoost the size of each group. For this table the group sizes are `[3, 3]`. XGBoost only builds pairs inside a group, so it never compares a magnesium product with a vitamin d product. The diagram lists the six training pairs that LambdaMART builds from this table.

```mermaid
---
config:
  flowchart:
    wrappingWidth: 480
---
flowchart TB
    subgraph G1["qid 2: vitamin d, 3 training pairs"]
        D["Vitamin D3 (0.8)<br><i>should rank above</i><br>Vitamin D3 with K2 (0.5)"] ~~~ E["Vitamin D3 (0.8)<br><i>should rank above</i><br>Fish oil (0.2)"] ~~~ F["Vitamin D3 with K2 (0.5)<br><i>should rank above</i><br>Fish oil (0.2)"]
    end
    subgraph G0["qid 1: magnesium, 3 training pairs"]
        A["Magnesium glycinate (0.9)<br><i>should rank above</i><br>Magnesium citrate (0.4)"] ~~~ B["Magnesium glycinate (0.9)<br><i>should rank above</i><br>Zinc (0.1)"] ~~~ C["Magnesium citrate (0.4)<br><i>should rank above</i><br>Zinc (0.1)"]
    end

    classDef default fill:#f7f7f7,stroke:#525b66,stroke-width:1.5px,color:#1f2937
    style G1 fill:#f7f7f7,stroke:#aeb6bf,color:#1f2937
    style G0 fill:#f7f7f7,stroke:#aeb6bf,color:#1f2937
```

Evaluation uses the same groups. It scores each query on its own and then averages the scores, as [Metrics](metrics.md#how-query-scores-are-averaged) explains.

## What the model optimizes

The gem sets `objective: rank:ndcg`, which XGBoost implements as LambdaMART. LambdaMART pairs up documents in the same `qid` that have different labels. Each boosting round adds a tree fitted to the gradients of these pairs. For each pair, the gradient step raises the `score` of the document with the higher label and lowers the `score` of the other one. Only pairs that involve the top positions count, up to the cutoff that [`lambdarank_num_pair_per_sample`](config.md#model) sets. LambdaMART weights each pair by how much NDCG would change if the two documents swapped places. A swap near the top changes NDCG far more than a swap lower down, so most of the gradient goes to pairs at the top of the list. The labels are continuous decimals, so the gem sets `ndcg_exp_gain: false`. [Training objective](training-objective.md) explains the weighting and the settings.

## The main metric, NDCG@k

Users read the top of a result list, so the main metric should reward a good top and care less about the tail. NDCG@k does this, because lower ranks count less and `@k` stops counting after `k` results. It also uses each label as a number, so the gap between two continuous labels counts. The shipped config uses `ndcg@12` in three places: `model.hyperparameters.eval_metric` for early stopping, `optimization.metric_to_optimize` for the feature and hyperparameter search, and `evaluation.metrics` for the reported metrics. Each of these stages reads its own data split, as [Data splits](data-splits.md) explains. [Metrics](metrics.md#formulas) has the formulas.

## Three decoupled pipelines

The gem has three entry points, and none of them calls another. Each one is a class that you run with `.call(config)`. The diagram shows what each pipeline reads, and the table shows what it writes.

```mermaid
---
config:
  flowchart:
    wrappingWidth: 480
---
flowchart TB
    OS[("UBI data in OpenSearch")] --> D["Dataset pipeline"]
    D --> CSV[("CSV")]
    CSV --> O["Optimize pipeline"]
    O --> CFG[("Config file or SSM")]
    CSV --> M["Modelling pipeline"]
    CFG --> M
    M --> OUT("Model, metrics, optional deployment")

    classDef default fill:#f7f7f7,stroke:#525b66,stroke-width:1.5px,color:#1f2937
    classDef external fill:#cbd2d9,stroke:#465462,stroke-width:1.5px,color:#17212b
    class OS external
```

| Pipeline | Entry point | Writes |
|---|---|---|
| Dataset | `Ltr::DatasetAggregation::DatasetPipeline` | A CSV at `training.modelling_dataset_path`, local or S3 |
| Optimize | `Ltr::Optimize::OptimizePipeline` | Chosen features and hyperparameters, in the config file and optionally SSM |
| Modelling | `Ltr::Train::ModellingPipeline` | A trained model, metrics and an optional deployment |

Each pipeline writes its result to a file or a setting that the next pipeline reads, so you can rerun one stage alone. The dataset pull from OpenSearch is the slowest stage and the optimize pipeline trains many models, so you run both less often than the cheap modelling pipeline. [Optimization](optimization.md) explains how the optimize pipeline picks the features and the hyperparameters.
