# Public API stability

These entry points are used by host apps. Their signatures must stay stable.

## Pipelines and inference

- `Ltr::DatasetAggregation::DatasetPipeline.call(config)`, `Ltr::Optimize::OptimizePipeline.call(config)` and `Ltr::Train::ModellingPipeline.call(config)`. Each returns a `Ltr::PipelineResult`. The keys are in [Host integration](host-run-pipelines.md#run-the-pipelines-from-ruby). The `metrics` and `optimization_split_metrics` hashes of `ModellingPipeline` use lowercase metric names as keys, such as `"ndcg@5"`, whatever case the config uses.
- `Ltr::Inference::Base.call(payload, config, backend_type = nil, **options)`. The local backend reads `options[:custom_model_path]`. The SageMaker backend reads `options[:custom_model_endpoint]`.
- `Ltr::Inference::SagemakerClient.call(payload, config, custom_model_endpoint)` (`config` may be `nil` when `custom_model_endpoint` is given)
- `Ltr::Inference::LocalReranker.call(payload, config, custom_model_path = nil)`
- `Ltr::Inference::LocalReranker.reset!` clears the cached models. See [Inference](inference.md).

## Configuration and tasks

- `Ltr.configure` and the settings it yields: `logger`, `s3_client_builder`, `opensearch_connect_options_builder`, `error_reporter` and `root`
- `Ltr::ConfigLoader.new(base_config_path:, override_config_path: nil, validate: true)`, `#reload!` and `#save!`
- `Ltr::ConfigLoader` accessors (`model_name`, `seed`, `ssm`, `deploy`, `query_id_field`, `doc_id_field`, ...) and the writers `hyperparameters=`, `search_time_features=`, `feature_store_features=` and `optimized_features=`. `#all_features` returns `optimized_features` as is when it is set
- `Ltr::PipelineResult`, with `#[]` and `#to_h`
- `Ltr::Ssm::Loader.call(config, load_all_features:, load_feature_store_features:, load_hyperparameters:)`. All three keywords default to `false`.
- The `ltr:aggregate`, `ltr:optimize` and `ltr:train` rake tasks and their arguments. See [Rake tasks](rake-tasks.md).

## Errors

- `Ltr::Error`, `Ltr::ConfigurationError`, `Ltr::InvalidDatasetError`, `Ltr::DeployError` and `Ltr::SqliteError`. `SqliteError` has `#statement` and `#error_code`. See [Errors](errors.md).

## Subclassing hooks

- `Ltr::DatasetAggregation::DatasetEnricher.call(dataset, config:)` and `#fetch_features`. It receives the doc ids as they are in the dataset and returns a frame keyed by `dataset_builder.doc_id_field`. See [Dataset enrichers](dataset-enrichers.md).
- `Ltr::DatasetAggregation::LabelTransformer#transform(aggregated_data)`. It takes an `Ltr::Data::RowStore` and returns the labelled `RowStore`. See [Label transformers](label-transformers.md).
- `Ltr::DatasetAggregation::PerQueryLabelTransformer#query_labels(values)`. A subclass overrides this private method. It gets the `raw_label` floats of one query and returns one label per value, in the same order. Do not override `transform`, because it groups the rows by `qid` and calls `query_labels` once per query. See [Label transformers](label-transformers.md#write-a-per-query-transformer).
- `Ltr::DatasetAggregation::PerQueryLabelTransformer.settings_from(label_transformer)`. A subclass may override it. It gets the `label_transformer` settings hash and returns the settings that `query_labels` reads from `settings`. The default returns `{}`. `ConfigValidator` also calls it when the config loads, so it runs before any dataset exists. Raise `Ltr::ConfigurationError` for a bad value.
- `Ltr::DatasetAggregation::LabelTransformer` helpers `config`, `pluck_column`, `set_labels` and `zero_labels`. Subclasses call them inside `transform`.

## Host entry points

- `Ltr::DatasetAggregation::UbiDataLoader.call(config, start_date: nil, end_date: nil, n_events: nil, custom_queries_filters: nil, custom_events_filters: nil)`. It loads UBI events and their queries from OpenSearch into memory. It fetches only events whose action is a cascade action, so `n_events` counts only those. It returns a hash with `:queries` and `:events`, which are arrays of hashes. Each query hash holds only the query id field, `user_query`, `query_attributes`, `timestamp`, the hit ids field and each `dataset_builder.additional_qid_fields` name. Each event hash holds only the query id field, `action_name` and `event_attributes`. A keyword left as `nil` gets a default. `start_date` and `end_date` must be plain `Date` objects. A `Time`, `DateTime` or `TimeWithZone` raises `ArgumentError`. Both are read as UTC dates. The window runs from `start_date` at `00:00:00Z` to `end_date` at `23:59:59Z`. When `start_date` is `nil`, it is `ubi_data_loader.max_days_ago` days before the current UTC date, so that key is required. When `end_date` is `nil`, it is the current UTC date. `n_events` is `ubi_data_loader.n_events`, so that key is required when `n_events` is `nil`. Each custom filter list is read from the file at `config.custom_filters`, or is `[]` when no file is set. It raises `Ltr::ConfigurationError` when `dataset_builder.conversion_rate_targets` is missing or empty, or a `conversion_features` action is neither `impression` nor a cascade action, or a cascade action's `<action>_count` column is not a usable name, or `dataset_builder.additional_qid_fields` is not an array of strings, holds a bad, reserved or repeated name, or holds a name equal to an `<action>_count` column. It raises `ArgumentError` when the dates or the event count are invalid, when a custom filter list is not an `Array`, or when `ubi_data_loader.opensearch.url` is blank. A connection error, a timeout, an HTTP 5xx error, a 408 or a 429 is tried up to 5 times in total, then raised. Any other OpenSearch error is raised at once, including every HTTP 4xx error except 408 and 429. See [Errors](errors.md).
- `Ltr::Metrics::MetricScores.call(preds, labels, metrics, min_relevance_grade: 1, ndcg_exp_gain: false)`. It scores one list of predictions against its labels. `metrics` is a list of specs such as `ndcg@10`. The names are `ndcg`, `map`, `mrr`, `precision` and `recall`. Without a cutoff, a spec uses every item. The case of a name does not matter, and the keys are lowercase. It returns a hash of spec to score, rounded to 4 places. It raises `ArgumentError` for any other name.

## Data helpers

- `Ltr::Data::Csv.read(config)`. `config` must respond to `modelling_dataset_path` and `doc_id_field`, as `Ltr::ConfigLoader` does. The `doc_id_field` column always loads as text. Its values are `String`, or `nil` for an empty cell. See [Modelling dataset CSV](dataset-csv.md#reading-rules).
- `Ltr::Data::Csv.standardize_nans(df)`
- `Ltr::Train::Utils.filter_features(df, features, mode)`

## UBI logging

- `Ltr::Ubi.query(config:, query_id:, user_query:, timestamp:, scores:, hit_ids:, application: nil, client_id: nil, query_response_id: nil)`
- `Ltr::Ubi.event(config:, query_id:, action_name:, doc_id:, timestamp:)`

`config:` is the `Ltr::ConfigLoader` of the model. Both methods raise `ArgumentError` when it is not one.

Anything else may change in a minor release. Breaking changes are listed in the [changelog](../CHANGELOG.md).

## Internal

These classes are called by the gem itself. The docs do not tell a host to call them. Each one may change in a minor release.

- `Ltr::PipelineTask.call(name, base_config_path: nil, override_config_path: nil)` (`lib/ltr/support/pipeline_task.rb`) is what the `ltr:*` rake tasks call. When `LTR_CONFIG` is set and only one path is passed, that path is the override and `LTR_CONFIG` is the base. `name` is `:aggregate`, `:optimize` or `:train`. It builds a `ConfigLoader`, runs the pipeline and logs a summary. It raises `ArgumentError` for an unknown name or when no config path is set. To run a pipeline from Ruby, call the pipeline class instead. See [Host integration](host-run-pipelines.md#run-the-pipelines-from-ruby). The path rules are in [Rake tasks](rake-tasks.md).
- `Ltr::Ssm::Saver.call(config)` (`lib/ltr/ssm/saver.rb`) is called by `OptimizePipeline` when `ssm.enabled` is the boolean `true`. It writes `all_features`, `feature_store_features` and `hyperparameters` to the three `ssm.*_param_path` parameters as JSON. It overwrites old values. It raises `ArgumentError` when a path is blank, when `all_features` or `hyperparameters` is empty, when `feature_store_features` is `nil`, or when a JSON value is over 8192 bytes. It writes with the `Intelligent-Tiering` tier, so a value over 4096 characters becomes an Advanced parameter. A host reads the values back with `Ssm::Loader` (above).
- `Ltr::Data::DatasetLoader.load(config)` (`lib/ltr/data/dataset_loader.rb`) is called by the optimize and train pipelines. It calls `Data::Csv.read` and `Data::Csv.standardize_nans`, then checks that the dataset has `qid`, `label` and `split`. It is also called by `XgbTrainer` and `XgbEvaluator` when they get no `df`. It raises `Ltr::InvalidDatasetError` for a missing column. It raises the same error for a missing local file, a missing header row and a non-numeric value in a numeric column. A host that wants a dataframe should call `Data::Csv.read` (above).
- `Ltr::Callable` (`lib/ltr/support/callable.rb`) gives a class the class method `.call(*args, **kwargs, &block)`. It runs `new(*args, **kwargs).call(&block)`. The base classes `DatasetEnricher` and `LabelTransformer` extend it, so a host subclass inherits `.call`. The pipeline calls `.call` on your class, so do not override `.call` or `#call`. Override `fetch_features` or `transform`.
- `Ltr::Optimize::UpdateConfig.call(config, paths: ...)` (`lib/ltr/optimize/update_config.rb`) is called by `ConfigLoader#save!`, which `OptimizePipeline` calls after it sets the new values on the loader. `paths:` limits the rewrite to those sections. A section the file lacks is added. It rewrites the `search_time_features`, `optimized_features`, `features` and `hyperparameters` sections of `config.writable_config_path` by matching lines, not YAML. Its rules and known limitations are in [Config](config.md#change-the-config-from-ruby).
- `Ltr::Deploy::SagemakerDeployer` is called by `Train::DeployGate`. Its hash is `result[:deployment][:endpoint]`. See [Host integration](host-run-pipelines.md#deployment-results).
- `Ltr::Deploy::LocalDeployer` is called by `ModellingPipeline`. Its hash does not reach the result. `ModellingPipeline` builds `result[:local_deployment]` as `{ deployed: true, reason: :local_saved, path: info[:path] }`. It builds `{ deployed: false, reason: :not_configured }` when `deploy.local` is not `true`. It builds `{ deployed: false, reason: :below_threshold, metric:, score:, threshold: }` when the `deploy.metric` score is below `deploy.minimum_metric_value`.
- `Ltr::Deploy::FeatureStoreDeployer` is called through `FeatureStoreDeployer.for_deployment` for `SagemakerDeployer` and `LocalDeployer`. Its hash never reaches the result.
- `Ltr::Data::Splits` (`lib/ltr/data/splits.rb`) holds the split names `TRAIN` (`"train"`), `VAL` (`"val"`) and `TEST` (`"test"`), the list `NAMES`, and `FALLBACK` (`TEST`). Its class methods pick a split for early stopping, optimization and evaluation. The rules are in [Modelling dataset CSV](dataset-csv.md#split-values).
- `Ltr::Optimize::FeatureSelection::Strategy` (`lib/ltr/optimize/feature_selection/strategy.rb`) is the base class of the strategies. Its `STRATEGIES` hash is closed. A host picks a strategy by name in config. See [Feature selection](feature-selection.md#choose-a-strategy).
