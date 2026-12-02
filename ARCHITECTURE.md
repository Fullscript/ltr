# Architecture

How the `ltr` gem is put together internally. For usage and configuration reference, see `README.md` and `docs/index.md`; for contributor conventions and commands, see `AGENTS.md`.

## Overview

`ltr` is a library, not an application — it exposes three independent pipelines plus an inference entry point, all sharing one configuration object. There is no long-running process or scheduler in the gem; a host app drives the pipelines, typically from cron through the `ltr:aggregate` / `ltr:optimize` / `ltr:train` rake tasks the gem ships (`lib/ltr/tasks/ltr.rake`, which the host loads with `load "ltr/tasks/ltr.rake"`).

```mermaid
flowchart LR
    subgraph aggregation [Dataset aggregation]
        UbiDataLoader -->|queries and events| DatasetBuilder
        DatasetBuilder -->|labelled dataset| DatasetEnricher
        DatasetEnricher -->|text columns| EnrichedColumnEncoder
        EnrichedColumnEncoder --> DatasetSaver
    end

    subgraph optimize [Optimization]
        OptimizeFeatures --> OptimizeHyperparameters
        OptimizeHyperparameters --> SsmSaver[Ssm::Saver / UpdateConfig]
    end

    subgraph train [Training]
        XgbTrainer --> XgbEvaluator
        XgbEvaluator --> SagemakerDeployer
        SagemakerDeployer --> FeatureStoreDeployer
    end

    subgraph inference [Inference]
        InferenceBase[Inference::Base] --> LocalReranker
        InferenceBase --> SagemakerClient
    end

    DatasetSaver -->|"CSV (local or S3)"| OptimizeFeatures
    DatasetSaver -->|"CSV (local or S3)"| XgbTrainer
    SsmSaver -->|SSM parameters| XgbTrainer
    SagemakerDeployer -->|endpoint| SagemakerClient
```

The pipelines are decoupled: each reads its inputs from disk/S3/SSM rather than from the previous pipeline's return value, so they can be run, re-run, and scheduled independently.

## Building blocks

**`Ltr::Callable`** (`lib/ltr/support/callable.rb`) — the pervasive pattern. A class `extend`s it to get a class-level `.call(*args, **kwargs, &block)` that instantiates and calls the instance. Almost every unit of work (pipelines, builder steps, deployers, transformers) is a `Callable` service with an `initialize` + `call`. New units of work should follow this shape.

**`Ltr::PipelineResult`** (`lib/ltr/support/pipeline_result.rb`) — the immutable value object each pipeline returns. Read an output with `result[:key]`. `result.to_h` returns a mutable copy of the output hash. A failed pipeline raises.

**`Ltr::Configuration`** (`lib/ltr/configuration/configuration.rb`) — the global host-integration shim held at `Ltr.config`. Separate from pipeline config. It provides `logger`, `s3_client`, `root`, `error_reporter`, and `opensearch_connect_options`, each defaulting to standalone values (`Rails.logger` when Rails is loaded for `logger`). A host sets `s3_client_builder` and `opensearch_connect_options_builder` explicitly. `Ltr.configure { |c| ... }` overrides them; `Ltr.reset_config!` resets (used per-example in specs). It holds no pipeline loader. `Ltr::Ubi.query` and `Ltr::Ubi.event` take the model's `Ltr::ConfigLoader` as `config:` on each call.

**`Ltr::ConfigLoader`** (`lib/ltr/configuration/config_loader.rb`) — the pipeline config. Loads a base YAML (example `lib/ltr/configuration/example_config.yml`), deep-merges an optional override file on top, ERB-evaluates both (so values read ENV), validates via `ConfigValidator`, and exposes typed section accessors (`model_name`, `deploy`, `ssm`, `search_time_features`, ...). It is mutable — `OptimizePipeline` writes optimized features/hyperparameters back and `save!` persists to the override (or base) file.

**Zeitwerk autoloading** (`lib/ltr.rb`) — no manual requires within `lib/ltr/`. Several directories are `collapse`d so their files sit directly under a parent namespace (e.g. `dataset_aggregation/labels/*` → `Ltr::DatasetAggregation::*`). `deploy/artifacts` is ignored (Python inference code shipped to SageMaker, not Ruby).

## The three pipelines

### DatasetAggregation::DatasetPipeline
Load → build → enrich → save.
1. `UbiDataLoader` pulls UBI `queries`/`events` from OpenSearch in batches.
2. `DatasetBuilder` turns them into a labelled dataset (see below).
3. An optional host-supplied `DatasetEnricher` subclass (resolved by class name from config) joins in product features. `EnrichedColumnEncoder` then one-hot encodes the text columns it added into `<column>_<value>` flags. The flag names are saved with the one-hot column names in the `.serving.json` file.
4. `DatasetSaver` writes a gzipped CSV locally or to S3.

Steps 1–2 are the `ruby` aggregation engine, the default. `dataset_builder.aggregation_engine: sqlite` swaps them for the out-of-core engine below; steps 3–4 are unchanged either way.

### Optimize::OptimizePipeline
Load dataset → `OptimizeFeatures` (feature selection, greedy backward by default) → `OptimizeHyperparameters` (Bayesian optimization, implemented in-repo via `GaussianProcess` + `CholeskyDecomposition` + `SearchSpace`) → write results back into the config (`UpdateConfig`) and, when `ssm.enabled`, to SSM (`Ssm::Saver`). Pre-loads existing hyperparameters from SSM when enabled. [Optimization](docs/optimization.md) explains the trial loop.

### Train::ModellingPipeline
Load dataset → `XgbTrainer` (XGBoost ranker) → `XgbEvaluator` (configured metrics) → conditional deploy. Deployment is gated twice: `SagemakerDeployer` runs only when `deploy.enabled` and the chosen metric meets `deploy.minimum_metric_value`; `LocalDeployer` runs when `deploy.local` and the same metric meets the same minimum, whatever `deploy.enabled` is. `Train::DeployMetric` reads the metric name, the threshold and the score for both. `Train::DeployGate` (`call` and its private `validate_inputs!`) holds the SageMaker gate, and `ModellingPipeline` holds the local one.

## DatasetBuilder step chain

`DatasetBuilder` threads a shared `Context` through an ordered chain of step objects. The chain, the cascade examination model and the label target are in [Dataset builder steps](docs/dataset-builder-steps.md) and [Labels from behavior](docs/labels-from-behavior.md).

## The `sqlite` aggregation engine

The `sqlite` engine is an opt-in, out-of-core replacement for `UbiDataLoader` and the first three builder steps, for pulls that no longer fit in RAM. `DatasetPipeline#build_with_sqlite_engine` threads one `SqliteStaging` through `SqliteUbiDataLoader` → `SqliteAggregator` → `AggregatedSqliteLoader` → `DatasetFinalizer`. A failure discards the database and re-raises. How to choose an engine and what both engines give are in [Aggregation engines](docs/aggregation-engines.md#what-both-engines-give).

## Inference

`Inference::Base` (`lib/ltr/inference/base.rb`) is the dispatcher: it picks the `local` backend when `deploy.local` is set, otherwise `sagemaker`, and delegates to `LocalReranker` or `SagemakerClient`. Callers can force a backend or pass a custom model path/endpoint. `SagemakerClient.call` is a stable public API consumed by host apps.

## Data representation

Tabular data flows as `Rover::DataFrame` (a Ruby dataframe) plus `Ltr::Data` helpers (`Csv`, `DatasetLoader`, `RowStore`). `DatasetLoader.load` reads the modelling CSV from a local path or `s3://` URI. Numerics lean on `numo-narray`/`matrix`.

## External systems

- **OpenSearch** — source of UBI training data (read).
- **S3** — datasets, model tarballs, feature-store JSON (via `Ltr.config.s3_client`).
- **SSM Parameter Store** — persisted optimized features/hyperparameters.
- **SageMaker** — model/endpoint deployment (`deploy/`) and runtime invocation (`inference/`). The Python scoring code lives in `lib/ltr/deploy/artifacts/code/`.
