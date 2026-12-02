# `lib/ltr`

Implementation of the `ltr` gem: learning-to-rank pipelines for search result reranking. The code is loaded by `lib/ltr.rb`, which requires dependencies, sets up the Zeitwerk autoloader, and exposes the `Ltr.config` / `Ltr.configure` host-integration hooks. Everything under this directory lives in the `Ltr::` namespace.

The gem is organised as three independent pipelines that share a single `Ltr::ConfigLoader` configuration — dataset aggregation, optimization, and training — plus the inference path used at query time. See `ARCHITECTURE.md` for the end-to-end architecture and `docs/index.md` for usage.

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
| `metrics/` | Ranking evaluation metrics (e.g. NDCG) and per-query score computation. |
| `optimize/` | The optimization pipeline: greedy feature selection and Bayesian hyperparameter tuning (Gaussian process, search space, config persistence). |
| `ssm/` | Reading and writing optimized features/hyperparameters to AWS SSM Parameter Store. |
| `support/` | Small cross-cutting helpers: the `Callable` mixin, `PipelineResult` value object, and the gem version. |
| `train/` | The training pipeline: XGBoost trainer and evaluator, evaluation caching, and shared training utilities. |

## Files

| File | Purpose |
|---|---|
| `ubi.rb` | Pure builder methods (`Ltr::Ubi.query` / `.event`) that shape host-supplied arguments, and the caller's `Ltr::ConfigLoader` passed as `config:`, into `ubi_queries` / `ubi_events` document Hashes for logging — no datastore writes. |
