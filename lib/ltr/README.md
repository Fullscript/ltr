# `lib/ltr`

This directory implements the `ltr` gem's learning-to-rank pipelines and reranking. It turns search behaviour into a dataset and trains a model to score search results. The three pipelines (dataset aggregation, optimization and training) all accept the same `Ltr::ConfigLoader` class. Each rake task loads its own config. The inference path reranks results at query time. A host runs `require "ltr"`, which loads `lib/ltr.rb` to set up the autoloader and `Ltr.configure`. The classes live in the `Ltr::` namespace. See `ARCHITECTURE.md` for the architecture and `docs/index.md` for usage.

## Subfolders

| Folder | Purpose |
|---|---|
| `configuration/` | Loading, validating, and merging the YAML pipeline config, plus the global host-integration `Configuration`. |
| `data/` | Low-level data primitives: CSV reading, the `Rover::DataFrame` helpers, dataset loading, and the in-memory row store. |
| `dataset_aggregation/` | The dataset aggregation pipeline: load UBI data, build a labelled dataset step by step, enrich it, transform labels, and persist it. |
| `deploy/` | Deployment of trained models — packaging inference artifacts, pushing to SageMaker, writing the feature store, and local persistence. |
| `errors/` | The gem's own exception classes, all descending from `Ltr::Error`. |
| `features/` | Feature engineering and encoding shared across training and inference (derived rank/relative-score features, feature transformation, encoders). |
| `inference/` | Runtime reranking: a dispatcher that routes to either the SageMaker endpoint or the local reranker. |
| `metrics/` | Ranking evaluation metrics and per-query score computation. |
| `optimize/` | The optimization pipeline: greedy feature selection and Bayesian hyperparameter tuning (Gaussian process, search space, config persistence). |
| `ssm/` | Reading and writing optimized features/hyperparameters to AWS SSM Parameter Store. |
| `support/` | Small cross-cutting helpers: the `Callable` mixin, `PipelineResult` value object, and the gem version. |
| `train/` | The training pipeline: XGBoost trainer and evaluator, evaluation caching, and shared training utilities. |

## Files

| File | Purpose |
|---|---|
| `ubi.rb` | Builds query and event records from search data and a `Ltr::ConfigLoader`. `Ltr::Ubi.query` and `Ltr::Ubi.event` only return the records. The host writes them to its datastore. |
