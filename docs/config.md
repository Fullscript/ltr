# Config

This page explains how to load a pipeline config and choose its settings. It gives the value used when a key is missing and points to the pages that explain what the settings do.

## Glossary

| Term | Meaning |
|---|---|
| Config loader | An `Ltr::ConfigLoader`, the object that holds the pipeline config. It reads the base YAML file, merges an optional override file on top, runs ERB and checks the values. |
| Data split | One of `train`, `val` and `test`. Every row for a `user_query` goes into the same split. |
| Feature | A named number that describes one candidate, such as `bm25_name` or `purchase_count`. For each candidate, the model reads one value for each feature it uses. |
| Feature store | A table of feature-store values that deploy ships with the model when `feature_store.include_in_deployment` is `true`. Inference looks up a value in it by feature name and doc id, only when the request fields have no value for that feature. |
| Hyperparameter | A training setting that the model does not learn from the data, such as `max_depth` or `learning_rate`. The config keeps them under `model.hyperparameters`. `ltr:optimize` searches for better values. |
| SSM | AWS Systems Manager Parameter Store. When `ssm.enabled` is `true`, the optimize pipeline writes its chosen features and hyperparameters there, and the modelling pipeline reads them. |
| UBI | User Behavior Insights, the query and event logs that the host app writes to OpenSearch. The example config sets the index names to `ubi_queries` and `ubi_events`. |
| XGBoost | The gradient-boosted tree library that trains the model and scores the candidates. The gem uses its `rank:ndcg` objective. |

The full list is in the [glossary](glossary.md).

## How a config file is loaded

Copy `lib/ltr/configuration/example_config.yml` into your app and edit it. The gem loads it only when you pass its path. [Rake tasks](rake-tasks.md#pass-the-config-paths) shows how to pass the paths. [Host integration](host-integration.md#build-the-loader-for-ltrubi) shows how to build a loader in Ruby.

`Ltr::ConfigLoader` runs [ERB](https://docs.ruby-lang.org/en/master/ERB.html) on each file and parses the result as YAML. It merges an optional override into the base file. The table shows how a value in the override affects the merged config.

| Override value | Result |
|---|---|
| A null value for an existing key | Keep the base value. |
| A new key | Add the key and its value. |
| A mapping for a key whose base value is also a mapping | Merge the two mappings by key. |
| Any other value | Replace the base value. Use `[]` to clear a list or `false` to turn off a boolean. |

The loader checks the merged values and raises `Ltr::ConfigurationError` for an invalid setting. It logs a warning for an unknown key. Pass `validate: false` to `Ltr::ConfigLoader.new` to skip these checks. Unknown `feature_engineering` methods still raise `ArgumentError`.

## seed

`seed` is an integer that defaults to `1967`. It seeds the query shuffle, negative downsampling, hyperparameter search and XGBoost training.

## model

`model.name` is required when the `model` section is present. The example config sets the name to `ltr-model`. The SageMaker endpoint is named `<model.name>-endpoint`.

Training starts with `model.hyperparameters`, a mapping that defaults to `{}`. When `ssm.enabled` is `true`, training uses a saved SSM value only if its key is in `optimization.hyperparameter_search_space`. Keys without a saved value and keys outside the search space use the config values. If a tuned key is removed from the search space, training uses its config value. The next `ltr:optimize` writes that config value to SSM, replacing the tuned value. Move any SSM value you want to keep outside the search space into `model.hyperparameters`. With no search space, training uses only config hyperparameters. Training still raises `Aws::SSM::Errors::ParameterNotFound` if SSM is enabled and the parameter is missing.

The gem omits unset (`null`) values and passes the other hyperparameters to XGBoost. The table shows settings that the gem uses or that affect ranking. [Training objective](training-objective.md) explains the ranking settings in the example config. The [XGBoost 3.4 parameter reference](https://github.com/dmlc/xgboost/blob/v3.4.0/doc/parameter.rst) describes the other XGBoost keys. The [ranking parameter source](https://github.com/dmlc/xgboost/blob/v3.4.0/src/common/ranking_utils.h) gives the pair count defaults.

| Key | Missing | Example config | What it does |
|---|---|---|---|
| `model.hyperparameters.objective` | `objective: reg:squarederror` | `rank:ndcg` | Sets the training objective. |
| `model.hyperparameters.eval_metric` | `eval_metric: rmse` for the default objective. For `rank:ndcg`, see below. | `ndcg@12` | Sets the metric XGBoost watches during training. |
| `model.hyperparameters.ndcg_exp_gain` | `ndcg_exp_gain: true` | `false` | Set `false` for linear gain and fractional labels. See [Metrics](metrics.md). |
| `model.hyperparameters.lambdarank_num_pair_per_sample` | `lambdarank_num_pair_per_sample: 32` for `topk`, `1` for `mean` | `12` | With XGBoost's default `topk` pair method, this sets the number of top positions whose pairs get a pairwise gradient. |
| `model.hyperparameters.n_estimators` | `100` rounds | `500` rounds | Sets the maximum number of boosting rounds. |
| `model.hyperparameters.early_stopping_rounds` | No early stopping | `20` rounds | Stops training after this many rounds without an improvement. |
| `model.hyperparameters.verbose_eval` | `false` | `10` rounds | Logs the evaluation metric at the given interval. `true` logs every round and `false` logs none. |

With `objective: rank:ndcg` and `lambdarank_pair_method: topk`, the default `eval_metric` is `ndcg` with a cutoff set by `lambdarank_num_pair_per_sample`. With `lambdarank_pair_method: mean`, it is `ndcg` without a cutoff. Other objectives choose their own default metric.

## training

The table lists settings for training. [Data splits](data-splits.md#which-split-each-stage-reads) explains how the gem uses each split and what happens when it has no rows.

| Key | Missing | Rule |
|---|---|---|
| `training.nthread` | XGBoost chooses its thread count. | Set an integer thread count. The example config uses `LTR_NTHREAD` or `4` threads. |
| `training.early_stopping_split` | `test` | Set `train`, `val` or `test`. |
| `training.modelling_dataset_path` | Required when the `training` section is present. | Set a path ending in `.csv`. A relative path starts at `Ltr.config.root`. An `s3://` URL is also allowed. See [Modelling dataset CSV](dataset-csv.md). The example config sets the path to `tmp/ltr/data/ltr_dataset.csv`. |
| `training.s3_region` | Unset | Set the AWS region for SageMaker deploy. The example config sets `us-east-1`. |

## Features

The table lists the feature settings. [Features](features.md) explains what the host logs and sends at query time, and describes the derived columns and their inputs.

| Key | Type | Missing value | What it does |
|---|---|---|---|
| `search_time_features` | List of names | `[]` | Lists search-time features. The example config lists `relevancy`, `bm25_name` and `bm25_description`. |
| `optimized_features` | List of names | No default | Lists the feature names that `ltr:optimize` chose. |
| `feature_engineering` | List | `[]` | Set `rank`, `relative_score` or both to add derived search-time features per logged request before filtering and downsampling. The example config sets both. |

When `optimized_features` is missing or empty, training uses `search_time_features`, the feature engineering names and `feature_store.features`. Run `ltr:optimize` again after you change `search_time_features` or `feature_store.features`, so this list stays current. [Features](features.md#which-features-the-model-reads) explains how training picks its list, including when SSM is on.

## feature_store

The table lists the feature-store settings. [Features](features.md) explains the values and how inference uses them.

| Key | Missing | Rule |
|---|---|---|
| `feature_store.features` | `[]` | List the feature-store feature names. The example config lists `purchase_count`, `add_to_cart_count` and `view_count`. Set the key when including the store in a deployment. |
| `feature_store.include_in_deployment` | `false` | Set `true` to include the feature store in the local model file or SageMaker package. The example config sets `true`. |

## feature_transformations

`feature_transformations` is a mapping and defaults to `{}`. Each key is `log1p`, `sqrt` or `z_score`. Its value is a list of feature names. [Feature transforms](features.md#feature-transforms) explains the transforms and how inference applies them.

## evaluation

The table lists the evaluation settings. [Metrics](metrics.md) explains the metric names and relevance threshold. `model.hyperparameters.eval_metric` is a separate metric computed by XGBoost during training.

| Key | Missing | Rule |
|---|---|---|
| `evaluation.metrics` | Required when the `evaluation` section is present. | Set a non-empty list of metrics. The example config lists `map@10`, `mrr@10`, `ndcg`, `ndcg@5`, `ndcg@12`, `precision`, `precision@5` and `recall@5`. |
| `evaluation.split` | `test` | Set `train`, `val` or `test`. |
| `evaluation.min_relevance_grade` | Unset | Set a numeric label threshold for `map`, `mrr`, `precision` and `recall`. It takes precedence over the percentile. |
| `evaluation.min_relevance_percentile` | Unset | Set a number above 0 and below 100 when no grade is set. The example config sets `60` percent. |

## optimization

The table lists the search settings. [Optimization](optimization.md) explains how the search works. [Feature selection](feature-selection.md) compares the strategies.

| Key | Missing | Rule |
|---|---|---|
| `optimization.split` | `val` | Score trials on `train`, `val` or `test`. |
| `optimization.metric_to_optimize` | Required for the search. | Set a metric to maximize. The example config sets `ndcg@12`. |
| `optimization.complexity_penalty` | `0` | Set a number to penalize larger feature sets. The example config sets `0.0001`. |
| `optimization.min_features` | `1` feature | Set the smallest feature set to try. The example config sets `4` features. |
| `optimization.feature_selection.strategy` | `greedy_backward` | Set `greedy_backward`, `importance_ranked` or `rfe`. |
| `optimization.search_time_features` | `[]` | List the candidate search-time features. |
| `optimization.feature_store_features` | `[]` | List the candidate feature-store features. |
| `optimization.iterations` | `50` trials | Set an integer of at least `0` for the guided trials. |
| `optimization.n_init` | `5` trials | Set an integer of at least `1` for the initial trials. |
| `optimization.hyperparameter_search_space` | Required for the hyperparameter search. | Set a non-empty mapping. Give each hyperparameter numeric `min` and `max` bounds with `min` at most `max`. |

### optimization.bayesian_optimizer

The table lists the optional settings for the Bayesian search. [Optimization](optimization.md#the-hyperparameter-search) explains how they affect the trials.

| Key | Missing | Rule |
|---|---|---|
| `optimization.bayesian_optimizer.candidates_per_iteration` | `1000` candidates | Set an integer of at least `1`. |
| `optimization.bayesian_optimizer.noise_variance` | `0.1` | Set a number of at least `0`. |
| `optimization.bayesian_optimizer.kernel_lengthscale` | `0.3` | Set a number above `0`. |
| `optimization.bayesian_optimizer.kernel_variance` | `1.0` | Set a number above `0`. |
| `optimization.bayesian_optimizer.ei_xi` | `0.5` | Set a number of at least `0` for the exploration margin. |
| `optimization.bayesian_optimizer.early_stopping_patience` | `10` trials | Set an integer of at least `1`. |
| `optimization.bayesian_optimizer.early_stopping_threshold` | `0.0001` | Set a number of at least `0`. |
| `optimization.bayesian_optimizer.local_refinement_fraction` | `0.2` | Set a number from `0` up to but not including `1`. |
| `optimization.bayesian_optimizer.local_refinement_top_k` | `5` candidates | Set an integer of at least `1`. |
| `optimization.bayesian_optimizer.local_refinement_radius_start` | `0.2` | Set a number of at least `0`. |
| `optimization.bayesian_optimizer.local_refinement_radius_end` | `0.02` | Set a number of at least `0`. |
| `optimization.bayesian_optimizer.optimize_hyperparameters_every` | `10` trials | Set an integer of at least `0`. Set `0` to turn off kernel refitting. |

## ubi_data_loader

The table lists the OpenSearch source settings. [UBI documents](ubi-documents.md#which-documents-the-pipeline-reads) explains which documents the pipeline reads.

| Key | Missing | Rule |
|---|---|---|
| `ubi_data_loader.n_events` | Required | Set a positive event count. The example config sets `10000` events. |
| `ubi_data_loader.max_days_ago` | Required | Set the number of UTC days to look back. The example config sets `30` days. |
| `ubi_data_loader.batch_size` | `100` documents on `ruby` and `10000` on `sqlite` | Set the OpenSearch page size. The example config sets `10000` documents. |
| `ubi_data_loader.opensearch.url` | Required | Set the OpenSearch URL. The example config reads `OPENSEARCH_URL`. |
| `ubi_data_loader.opensearch.username` | Unset | Set the OpenSearch username. The example config reads `OPENSEARCH_USERNAME`. |
| `ubi_data_loader.opensearch.password` | Unset | Set the OpenSearch password. The example config reads `OPENSEARCH_PASSWORD`. |
| `ubi_data_loader.index.queries` | Required for the search | Set the query index name. The example config sets `ubi_queries`. |
| `ubi_data_loader.index.events` | Required for the search | Set the event index name. The example config sets `ubi_events`. |
| `ubi_data_loader.custom_filters` | No extra filters | Set a path to a YAML file with `queries` and `events` lists of OpenSearch filter clauses. |

## dataset_builder

The table lists settings for building the dataset. [Labels from behavior](labels-from-behavior.md) explains the cascade and negatives. [Data splits](data-splits.md) explains the split ratios.

| Key | Missing | Rule |
|---|---|---|
| `dataset_builder.aggregation_engine` | `ruby` | Set `ruby` or `sqlite`. See [Aggregation engines](aggregation-engines.md). |
| `dataset_builder.split_ratios` | `train: 0.7`, `val: 0.15`, `test: 0.15` | Set all three shares to numbers from `0` to `1`. They must sum to `1` and `train` must be above `0`. |
| `dataset_builder.query_id_field` | `query_id` | Set the query id field name. |
| `dataset_builder.doc_id_field` | `doc_id` | Set the document id field name. |
| `dataset_builder.hit_ids_field` | `query_response_hit_ids` | Set the field that lists the returned document ids in order. |
| `dataset_builder.additional_qid_fields` | `[]` | List extra fields that distinguish query groups. Names must be unique and use lowercase letters, digits or underscores. They cannot start with a digit, be reserved or match an action count column. |
| `dataset_builder.should_shuffle_data` | `true` | Set `false` to keep query order before splitting. |
| `dataset_builder.min_documents_per_query` | `3` documents | Set a positive integer. Queries with fewer documents are dropped. |
| `dataset_builder.label_quantiles` | `10` buckets | Set an integer of at least `3` for `QuantileLabelTransformer`. Other transformers ignore it. |
| `dataset_builder.cascade_cutoff` | `true` | Set `false` to keep documents below the cascade cutoff. |
| `dataset_builder.negative_downsample_ratio` | Keep every negative | Set a positive number to limit negatives per query relative to examined documents. It requires `dataset_builder.cascade_cutoff: false`. |
| `dataset_builder.debug_mode` | `false` | Set `true` to inspect label counts. Do not train on the resulting dataset. See [Check a label](labels-from-behavior.md#check-a-label-with-debug_mode). |

### dataset_builder.conversion_rate_targets

`dataset_builder.conversion_rate_targets` is a list of mappings and is required for aggregation. The example config's entries and their meaning are in [Labels from behavior](labels-from-behavior.md#conversion-rate-targets). The table lists the keys in each entry.

| Key | Missing | Rule |
|---|---|---|
| `dataset_builder.conversion_rate_targets[].name` | Required | Name the target. |
| `dataset_builder.conversion_rate_targets[].numerator` | Required | Name the numerator count column. |
| `dataset_builder.conversion_rate_targets[].denominator` | `impression_count` | Name the denominator count column. |
| `dataset_builder.conversion_rate_targets[].weight` | Required | Set a number of at least `0`. |
| `dataset_builder.conversion_rate_targets[].nu` | Required | Set a number above `0` for smoothing. |
| `dataset_builder.conversion_rate_targets[].allow_invariant_violation` | `false` | Set `true` to log and keep a row whose numerator exceeds its denominator. |

### dataset_builder.conversion_features

`dataset_builder.conversion_features` is a list of mappings and defaults to `[]`. Each entry needs `name`, `numerator` and `denominator`. Name count columns for `numerator` and `denominator` using `impression_count` or a cascade action from the rate targets with `_count` added. The example config lists `cart_conversion` and `purchase_conversion`. [Features](features.md) explains how the gem computes them.

## dataset_aggregation

The table lists settings for the `sqlite` engine. The `ruby` engine does not read them. [Aggregation engines](aggregation-engines.md) explains how to choose an engine.

| Key | Missing | Rule |
|---|---|---|
| `dataset_aggregation.staging_root` | System temp folder | Set a folder for the working database. A relative path starts at `Ltr.config.root`. |
| `dataset_aggregation.sqlite.cache_size_mb` | `256` megabytes | Set a positive integer for the SQLite cache. |
| `dataset_aggregation.sqlite.page_size` | `8192` bytes | Set a power of two from `512` to `65536` bytes. |

## dataset_enricher

`dataset_enricher.class` is a class name and has no default. Set it to add your own document features. [Dataset enrichers](dataset-enrichers.md) explains how to write the class.

## label_transformer

`label_transformer.class` is a class name. A missing or blank value uses `Ltr::DatasetAggregation::IdentityLabelTransformer`. The example config sets `Ltr::DatasetAggregation::SqrtLabelTransformer`. [Label transformers](label-transformers.md) lists the classes and explains how to write your own.

The table lists settings for the per-query transformers. Other transformers ignore them.

| Key | Missing | Rule |
|---|---|---|
| `label_transformer.groups` | `5` groups | Set an integer of at least `2` for `PerQueryKMeansLabelTransformer`. |
| `label_transformer.offset` | `0` | Set a non-negative integer for `PerQueryKMeansLabelTransformer`. |
| `label_transformer.range` | `[0, 1]` | Set `[low, high]` for `PerQueryMinMaxLabelTransformer`. Both values must be numbers with `0 <= low < high`. |

## deploy

The table lists the deployment settings. Both local and SageMaker deploy require the chosen metric to meet the minimum. [Run the pipelines locally](run-locally.md) and [Run the pipelines on AWS](run-on-aws.md) show how to deploy.

| Key | Missing | Rule |
|---|---|---|
| `deploy.enabled` | Required for training | Set `true` to deploy to SageMaker or `false` to skip it. The example config sets `false`. |
| `deploy.local` | `false` | Set `true` to save a local model file. |
| `deploy.local_path` | Required when `deploy.local` is `true` | Set the model file path. A relative path starts at `Ltr.config.root`. The example config sets the path to `tmp/ltr/models/ltr_model.ubj`. |
| `deploy.sagemaker_bucket` | Required when `deploy.enabled` is `true` | Set the S3 bucket. The example config reads `SAGEMAKER_BUCKET`. |
| `deploy.execution_role` | Required when `deploy.enabled` is `true` | Set the AWS role for SageMaker. The example config reads `SAGEMAKER_EXECUTION_ROLE`. |
| `deploy.instance_type` | `ml.m5.large` | Set the SageMaker instance type. |
| `deploy.instance_count` | `1` instance | Set the number of SageMaker instances. |
| `deploy.image_uri` | SageMaker XGBoost `3.0-5` image for the region | Set an ECR image URI in the endpoint's region when the default is unavailable or you need a custom image. Use an [AWS XGBoost container](https://docs.aws.amazon.com/sagemaker/latest/dg/xgboost.html). |
| `deploy.metric` | Required when either deploy is on | Set a metric in `evaluation.metrics`. The example config sets `ndcg`. |
| `deploy.minimum_metric_value` | Required when either deploy is on | Set the minimum score. The example config sets `0.5`. |

## inference

The table lists the SageMaker client timeouts. [Inference](inference.md#timeouts-retries-and-fallback) explains retries and fallback.

| Key | Missing | Rule |
|---|---|---|
| `inference.sagemaker.open_timeout` | `0.5` seconds | Set the HTTP open timeout in seconds. |
| `inference.sagemaker.read_timeout` | `0.5` seconds | Set the HTTP read timeout in seconds. |

## ssm

The table lists the SSM settings. [Optimization](optimization.md#what-gets-written-back) explains what the pipeline saves and what training reads.

| Key | Missing | Rule |
|---|---|---|
| `ssm.enabled` | `false` | Set the boolean `true` to use SSM. |
| `ssm.all_features_param_path` | Required when SSM is enabled | Set the parameter path for the full feature list. The example config sets `/ltr/optimization/all_features`. |
| `ssm.feature_store_features_param_path` | Required when SSM is enabled | Set the parameter path for the feature-store list. The example config sets `/ltr/optimization/feature_store_features`. |
| `ssm.hyperparameters_param_path` | Required when SSM is enabled | Set the parameter path for the hyperparameters. The example config sets `/ltr/optimization/hyperparameters`. |
