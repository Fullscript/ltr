# Architecture

This page explains how the `ltr` gem is built. It covers the entry points a host app calls. It shows how each pipeline reads the previous pipeline's output from files and settings. It names the classes in each pipeline and the external systems each class reads or writes. [Learning to rank](docs/learning-to-rank.md) explains what each pipeline is for, and this page assumes you have read it. For usage, see [README.md](README.md), [Config](docs/config.md) and [the docs index](docs/index.md). For contributor conventions and commands, see [AGENTS.md](AGENTS.md).

## Glossary

| Term | Meaning |
|---|---|
| Data split | One of `train`, `val` and `test`. Every row for a `user_query` goes into the same split. |
| Feature store | A table of feature-store values that deploy ships with the model when `feature_store.include_in_deployment` is `true`. Inference looks up a value in it by feature name and doc id, only when the request fields have no value for that feature. |
| Feature transform | A `log1p`, `sqrt` or `z_score` step that `feature_transformations` applies to a feature column. Inference repeats the same steps on every value in the request fields. |
| Host app | The app that runs the search in OpenSearch, logs it to UBI and calls the gem to rerank the results. |
| Model file | The file that holds the trained model. It also holds the feature list, the feature transform steps and the one-hot column names. XGBoost picks the file format from the extension, so a `.ubj` path gives UBJSON and a `.json` path gives JSON. A local model file can also hold the feature store, in the XGBoost attribute `feature_store`. |
| Model package | The `model.tar.gz` file that the SageMaker deploy uploads to S3. It holds the model file as `xgboost-model.ubj` and the Python scoring code under `code/`. |
| Modelling CSV | The gzipped CSV that `ltr:aggregate` writes to `training.modelling_dataset_path` with `.gz` added. It has one row for each document in each query group, and a column for each feature. |
| One-hot column | A `<column>_<value>` column that `ltr:aggregate` makes from a text column, such as `query_type_brand`. It holds 1 for that value and 0 for any other. |
| Pipeline | One of the three entry points: dataset, optimize and modelling. None of them calls another. |
| `qid` | The id of one query group. The gem numbers the groups from 0. |
| S3 | Amazon S3, the AWS file storage service. It can hold the modelling CSV, the serving file and the model package. |
| SageMaker endpoint | The AWS SageMaker endpoint that the SageMaker deploy creates, named `<model.name>-endpoint`. `Ltr::Inference::SagemakerClient` sends it the payload and gets the scores back. |
| Serving file | The `<modelling_dataset_path without .csv>.serving.json` file that `ltr:aggregate` writes next to the modelling CSV. It holds the feature transform steps and the one-hot column names. Deploy copies both into the model file. |
| SSM | AWS Systems Manager Parameter Store. When `ssm.enabled` is `true`, the optimize pipeline writes its chosen features and hyperparameters there, and the modelling pipeline reads them. |
| UBI | User Behavior Insights, the query and event logs that the host app writes to OpenSearch. The shipped index names are `ubi_queries` and `ubi_events`. |
| XGBoost | The gradient-boosted tree library that trains the model and scores the candidates. The gem uses its `rank:ndcg` objective. |

The full list is in the [glossary](docs/glossary.md).

## How the pipelines pass data

The gem is a library. It has no process or scheduler of its own. A host app runs each pipeline from Ruby or schedules it through the rake tasks. Each pipeline reads its inputs from OpenSearch, a file, the config or SSM. It never reads the return value of another pipeline. You can run, rerun and schedule each pipeline on its own. The diagram shows what each pipeline reads and writes.

```mermaid
---
config:
  flowchart:
    wrappingWidth: 480
---
flowchart TB
    OS[("UBI queries and events<br>in OpenSearch")] --> D["DatasetPipeline"]
    D --> CSV[("Modelling CSV<br>local or S3")]
    CSV --> O["OptimizePipeline"]
    O --> CFG[("Config file<br>and SSM when enabled")]
    CSV --> M["ModellingPipeline"]
    CFG --> M
    M --> MOD[("SageMaker endpoint<br>or local model file")]
    MOD --> I["Inference::Base<br><i>called at search time</i>"]
```

The table names the class and the rake task of each pipeline.

| Pipeline | Class | Rake task |
|---|---|---|
| Dataset | `Ltr::DatasetAggregation::DatasetPipeline` | `ltr:aggregate` |
| Optimize | `Ltr::Optimize::OptimizePipeline` | `ltr:optimize` |
| Modelling | `Ltr::Train::ModellingPipeline` | `ltr:train` |

## Entry points

A host app uses the gem in four ways.

| Use | Entry point | What it does | More |
|---|---|---|---|
| Run a pipeline from Ruby | `Pipeline.call(config)` | Takes an `Ltr::ConfigLoader` and returns an `Ltr::PipelineResult`. | |
| Run a pipeline from rake | `lib/ltr/tasks/ltr.rake` and `Ltr::PipelineTask` (`lib/ltr/support/pipeline_task.rb`) | Builds a `ConfigLoader` from the config paths. Runs the pipeline and logs a result summary. | [Rake tasks](docs/rake-tasks.md) explains the config path arguments and `LTR_CONFIG`. |
| Rerank at search time | `Ltr::Inference::Base` | Scores candidates with the trained model. | [Inference](#inference) |
| Log UBI documents | `Ltr::Ubi.query` and `Ltr::Ubi.event` (`lib/ltr/ubi.rb`) | Build query and event documents for the dataset pipeline. Each takes the model's `Ltr::ConfigLoader` as `config:` for the id fields. They return hashes and write nothing. | [Logging UBI documents](docs/ubi-logging.md) |

## Shared classes

| Class | File | What it does |
|---|---|---|
| `Ltr::Callable` | `lib/ltr/support/callable.rb` | Adds `.call(...)` as `new(...).call`. New units of work follow this shape. `DatasetBuilder` steps are the exception: each is built with a shared `Context` and called with the rows. |
| `Ltr::PipelineResult` | `lib/ltr/support/pipeline_result.rb` | Holds a frozen hash of pipeline outputs. Failures raise instead of returning a result. |
| `Ltr::Configuration` | `lib/ltr/configuration/configuration.rb` | Holds host settings at `Ltr.config`, not pipeline config. [Host integration](docs/host-integration.md) lists the settings and defaults. |
| `Ltr::ConfigLoader` | `lib/ltr/configuration/config_loader.rb` | Loads pipeline config from a base YAML file and an optional override, after running [ERB](https://docs.ruby-lang.org/en/master/ERB.html) on each file. `save!` rewrites the override file, or the base file when there is no override. See [Config](docs/config.md#how-a-config-file-is-loaded). |
| `Ltr::OptionalDependency` | `lib/ltr/support/optional_dependency.rb` | Loads optional gems when needed. It raises `Ltr::MissingDependencyError` when a gem is missing or outside its version limits. |
| [Zeitwerk](https://github.com/fxn/zeitwerk) | `lib/ltr.rb` | Autoloads classes under `lib/ltr/`. Collapsed folders put their classes in the parent namespace: `configuration`, `errors`, `support`, `dataset_aggregation/labels`, `dataset_aggregation/dataset_builder/steps` and `features/encoders`. |

## Dataset pipeline

`DatasetPipeline` turns UBI data into the modelling dataset. `dataset_builder.aggregation_engine` picks the engine for the first part of the work. Both engines end by calling `DatasetFinalizer`, so labelling, feature encoding and the data split run the same code for both. The diagram shows the classes each engine runs, and the steps both share.

```mermaid
---
config:
  flowchart:
    wrappingWidth: 480
---
flowchart TB
    subgraph SQLITE["sqlite engine"]
        S1["1b. SqliteUbiDataLoader<br><i>stages queries and events in SQLite</i>"] --> S2["2b. SqliteAggregator<br><i>aggregates them in SQL</i>"] --> S3["3b. AggregatedSqliteLoader<br><i>reads the aggregated rows</i>"]
    end
    subgraph RUBY["ruby engine (default)"]
        R1["1a. UbiDataLoader<br><i>loads queries and events into memory</i>"] --> R2["2a. DatasetBuilder<br><i>joins and aggregates them</i>"]
    end
    R2 --> F["4. DatasetFinalizer<br><i>labels, filters, features and split</i>"]
    S3 --> F
    F --> E["5. DatasetEnricher subclass<br><i>only when dataset_enricher.class is set</i>"]
    E --> EC["6. EnrichedColumnEncoder<br><i>one-hot encodes the enricher's text columns</i>"]
    EC --> TD["7. TransformStore<br><i>deletes the old serving file</i>"]
    TD --> SV["8. DatasetSaver<br><i>modelling CSV, local or S3</i>"]
    SV --> TS["9. TransformStore<br><i>serving file next to the CSV</i>"]
```

| Step | Class | What it does |
|---|---|---|
| 1a, `ruby` | `UbiDataLoader` | Loads UBI queries and events into memory. |
| 2a, `ruby` | `DatasetBuilder` | Runs `UbiJoiner`, `QueryAggregator` and `UserQueryAggregator` with a shared `Context`. It then runs `NegativeDownsampler` when `dataset_builder.negative_downsample_ratio` is set. |
| 1b, `sqlite` | `SqliteUbiDataLoader` | Stages UBI queries and events in SQLite. |
| 2b, `sqlite` | `SqliteAggregator` | Aggregates the staged data in SQL. |
| 3b, `sqlite` | `AggregatedSqliteLoader` | Reads the aggregated rows. |
| 4, both | `DatasetFinalizer` | Labels and filters rows. Encodes features and assigns data splits. `DatasetBuilder` calls it for the `ruby` engine. |
| 5, both | `DatasetEnricher` subclass | Adds product features when `dataset_enricher.class` is set. |
| 6, both | `Ltr::Features::EnrichedColumnEncoder` | After the enricher runs, `Ltr::Features::EnrichedColumnEncoder` one-hot encodes its text columns and adds their names to the one-hot column names. |
| 7, both | `Ltr::Features::TransformStore` | Deletes the old serving file. |
| 8, both | `DatasetSaver` | Writes the modelling CSV locally or to S3. |
| 9, both | `Ltr::Features::TransformStore` | Writes the serving file next to the CSV. |

[Labels from behavior](docs/labels-from-behavior.md) explains how the steps turn events into a label.

The `sqlite` engine does the same aggregation without holding the raw events in memory, for data pulls that do not fit in RAM. It keeps one `SqliteStaging` database in a temporary folder for the run. [Aggregation engines](docs/aggregation-engines.md) explains how to choose an engine and [how a `sqlite` dataset differs](docs/aggregation-engines.md#choose-an-engine).

## Optimize pipeline

`OptimizePipeline` picks the features and then the hyperparameters, and writes both back. The diagram shows its steps in the order they run.

```mermaid
---
config:
  flowchart:
    wrappingWidth: 480
---
flowchart TB
    L["DatasetLoader<br><i>reads the modelling CSV</i>"] --> S{"ssm.enabled?"}
    S -->|"true"| SL["Ssm::Loader<br><i>reads hyperparameters</i>"]
    S -->|"false"| F["OptimizeFeatures<br><i>selects features</i>"]
    SL --> F
    F --> H["OptimizeHyperparameters<br><i>tunes hyperparameters</i>"]
    H --> C["ConfigLoader#save!<br><i>writes the config file</i>"]
    C --> SS{"ssm.enabled?"}
    SS -->|"true"| SV["Ssm::Saver<br><i>writes features and hyperparameters</i>"]
    SS -->|"false"| END["Finished"]
    SV --> END
```

| Step | Class | What it does |
|---|---|---|
| 1 | `Ltr::Data::DatasetLoader` | Reads the modelling CSV. |
| 2 | `Ltr::Ssm::Loader` | Runs only when `ssm.enabled` is `true`. The pipeline uses saved values only for keys in `optimization.hyperparameter_search_space`. If the SSM parameter is missing, it uses the config values. |
| 3 | `OptimizeFeatures` | Runs the strategy in `optimization.feature_selection.strategy`. The strategies are in `lib/ltr/optimize/feature_selection/`. |
| 4 | `OptimizeHyperparameters` | Runs `BayesianOptimizer` on the chosen features. |
| 5 | `ConfigLoader#save!` | Rewrites the feature and hyperparameter sections of the config file. |
| 6 | `Ltr::Ssm::Saver` | Runs only when `ssm.enabled` is `true`. It writes the features and hyperparameters to SSM. |

Steps 3 and 4 share one `OptimizationDataset`, which caches the sorted rows of each split so that each trial does not sort them again. The Bayesian optimization is built into the gem. `GaussianProcess`, `CholeskyDecomposition`, `ExpectedImprovement`, `CandidateSelector` and `SearchSpace` are all in `lib/ltr/optimize/`. [Optimization](docs/optimization.md) explains the trials and the search, and [Feature selection](docs/feature-selection.md) compares the strategies.

## Modelling pipeline

`ModellingPipeline` trains and evaluates a model, then deploys it. The pipeline checks `deploy.local` before saving locally. When `deploy.local` is `true`, it requires `deploy.local_path`. It skips the save when the `deploy.metric` score is below `deploy.minimum_metric_value`. It does not check `deploy.enabled`. An error in the gate or in `SagemakerDeployer` stops the pipeline before the local save. The diagram shows the classes in the order they run.

```mermaid
---
config:
  flowchart:
    wrappingWidth: 480
---
flowchart TB
    DL["DatasetLoader<br><i>reads the modelling CSV</i>"] --> T["XgbTrainer<br><i>trains on the train split</i>"]
    T --> EV["XgbEvaluator<br><i>scores the evaluation split</i>"]
    EV --> OR["OptimizationSplitReport<br><i>compares split scores</i>"]
    OR --> G["DeployGate<br><i>checks deploy.enabled and deploy.minimum_metric_value</i>"]
    G -->|"passes"| SD["SagemakerDeployer<br><i>packages the model and<br>updates the endpoint</i>"]
    G -->|"disabled"| SKIP["No SageMaker deploy"]
    G -->|"too low"| LOW["No SageMaker deploy<br><i>checks local deploy settings</i>"]
    LOW --> END["No local save"]
    SD --> LC{"deploy.local?"}
    SKIP --> LC
    LC -->|"false"| END
    LC -->|"true"| LP["Check deploy.local_path"]
    LP --> LM{"deploy.metric score meets<br>deploy.minimum_metric_value?"}
    LM -->|"yes"| LD["LocalDeployer<br><i>saves the model file</i>"]
    LM -->|"no"| END
```

| Step | Class | What it does |
|---|---|---|
| 1 | `Ltr::Data::DatasetLoader` | Reads the modelling CSV. |
| 2 | `XgbTrainer` | Trains the model. When `ssm.enabled` is `true`, it reads features from SSM and uses saved hyperparameters only for keys in `optimization.hyperparameter_search_space`. It raises when SSM is enabled but has no features or hyperparameters. |
| 3 | `XgbEvaluator` | Computes the metrics in `evaluation.metrics` on the evaluation split. |
| 4 | `OptimizationSplitReport` | Scores the optimization split and logs the gap to the evaluation scores when the splits differ. |
| 5 | `Ltr::Train::DeployGate` and `SagemakerDeployer` | Skips the SageMaker deploy when `deploy.enabled` is `false`. Otherwise deploys to SageMaker when the `deploy.metric` score is at least `deploy.minimum_metric_value`. |
| 6 | `LocalDeployer` | Saves the model locally when `deploy.local` is `true` and the `deploy.metric` score is at least `deploy.minimum_metric_value`. `ModellingPipeline` requires `deploy.local_path` and does not check `deploy.enabled`. |

[Data splits](docs/data-splits.md) says which split each stage reads.

`SagemakerDeployer` and `LocalDeployer` start the same way. `TransformStore.write_model_attributes` reads the serving file and stores the transform steps and the one-hot column names as attributes of the model. When `feature_store.include_in_deployment` is `true`, `FeatureStoreDeployer` then builds the feature store from the modelling CSV. A document with no value in the CSV gets its value from the fallback feature totals in the serving file.

On SageMaker, `ModelPackager` builds the model package and uploads it to S3. Its `code/` folder holds `inference.py`, `requirements.txt`, `features.json` and, when it was built, `feature_store.json`. `SagemakerEndpoint` then creates the model and the endpoint config. It creates or updates the endpoint. It waits until the endpoint is in service. `LocalDeployer` stores the feature store in the model as the `feature_store` attribute, then saves the model file to `deploy.local_path`. [Train and deploy](docs/run-on-aws.md#train-and-deploy) shows the files in the model package.

## Inference

`Ltr::Inference::Base` (`lib/ltr/inference/base.rb`) sends a rerank request to one of two backends. A caller can name the backend. If it does not, `deploy.local` picks it. The diagram shows the two backends.

```mermaid
---
config:
  flowchart:
    wrappingWidth: 480
---
flowchart TB
    R["Rerank request"] --> B["Inference::Base<br><i>picks a backend</i>"]
    B --> L["LocalReranker<br><i>scores locally</i>"]
    B --> S["SagemakerClient<br><i>sends the request to the endpoint</i>"]
    L --> LM[("Local model file<br><i>model and feature store</i>")]
    S --> SM["SageMaker endpoint<br><i>scores with inference.py</i>"]
    SM --> MM[("Model file")]
    SM --> FS[("feature_store.json<br><i>when included</i>")]
```

The table shows how the two backends differ.

| Backend | Used when | Model it scores with | Where it reads the feature store |
|---|---|---|---|
| `LocalReranker` | `deploy.local` is `true` | The model file at `deploy.local_path`, or `custom_model_path` | The `feature_store` attribute of the model file |
| `SagemakerClient` | `deploy.local` is not `true` | The SageMaker endpoint, or `custom_model_endpoint` | `code/feature_store.json`, which `inference.py` reads on the endpoint |

The model file holds the feature transform steps. Both backends run those steps on each value in the request's `fields`. A feature that the request leaves out comes from the feature store, by doc id. A one-hot column that neither the request nor the store has counts as a raw `0`, which goes through the transform steps. [Inference](docs/inference.md) has the request and response format, and [How the model gets feature-store values](docs/features.md#how-the-model-gets-feature-store-values) explains the feature store lookup.

## External systems

The table lists which classes read and write each external system, and the gem each one needs.

| System | Read by | Written by | Gem |
|---|---|---|---|
| OpenSearch | `UbiDataLoader` and `SqliteUbiDataLoader` | None | `opensearch-ruby` |
| S3 | `Ltr::Data::Csv` for the modelling CSV, and `TransformStore` for the serving file | `DatasetSaver` for the modelling CSV, `TransformStore` for the serving file, and `ModelPackager` for the model package | `aws-sdk-s3` |
| SSM | `OptimizePipeline`, `XgbTrainer`, `XgbEvaluator`, `SagemakerDeployer` and `FeatureStoreDeployer` | `Ltr::Ssm::Saver` | `aws-sdk-ssm` |
| SageMaker | `SagemakerClient`, at search time | `SagemakerEndpoint` | `aws-sdk-sagemaker` and `aws-sdk-sagemakerruntime` |
| SQLite | The `sqlite` engine | The `sqlite` engine, in a temporary file | `sqlite3` |

S3 calls use `Ltr.config.s3_client`, and the OpenSearch client options come from `Ltr.config.opensearch_connect_options`. [Run the pipelines on AWS](docs/run-on-aws.md#before-you-start) lists the AWS resources to create.
