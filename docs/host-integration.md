# Host integration

This page shows how to set up the `ltr` gem in the app that runs your search. It covers the gem settings, the config loader for User Behavior Insights (UBI), the optional gems and the services the pipelines use. For the pipeline's YAML settings, see [Config](config.md).

## Glossary

| Term | Meaning |
|---|---|
| Config loader | An `Ltr::ConfigLoader`, the object that holds the pipeline config. It reads the base YAML file, merges an optional override file on top, runs ERB and checks the values. |
| Host app | The app that runs the search in OpenSearch, logs it to UBI and calls the gem to rerank the results. |
| Pipeline | One of the three entry points: dataset, optimize and modelling. None of them calls another. |
| S3 | Amazon S3, the AWS file storage service. It can hold the modelling CSV, the serving file and the model package. |
| SSM | AWS Systems Manager Parameter Store. When `ssm.enabled` is `true`, the optimize pipeline writes its chosen features and hyperparameters there, and the modelling pipeline reads them. |
| UBI | User Behavior Insights, the query and event logs that the host app writes to OpenSearch. The shipped index names are `ubi_queries` and `ubi_events`. |

The full list is in the [glossary](glossary.md).

## What the host app provides

The host app runs searches and records the results and user actions as UBI query and event documents in [OpenSearch](https://opensearch.org/). `Ltr::Ubi` builds the documents, but the host app writes them to the indices. The pipelines use those documents to train a model. The host app then sends search results to the model for reranking.

[Logging UBI documents](ubi-logging.md) shows how to build and index the documents. [Inference](inference.md) shows how to send results to a model. To try the full process on a laptop, follow [Run the pipelines locally](run-locally.md).

## Add the gems

Add `ltr` to your app's `Gemfile`. Add the optional gems for the features you use. The table shows the supported versions and when the gem loads each one.

| Gem | Version | Needed for |
|---|---|---|
| `opensearch-ruby` | `>= 4.0.0.pre.beta.5`, `< 5.a` | Loading UBI documents from OpenSearch |
| `sqlite3` | `~> 2.0` | The `sqlite` aggregation engine |
| `aws-sdk-s3` | `~> 1` | The default S3 client, for datasets, serving files and SageMaker model packages |
| `aws-sdk-ssm` | `~> 1` | Reading or writing SSM parameters |
| `aws-sdk-sagemaker` | `~> 1` | Deploying a model to SageMaker |
| `aws-sdk-sagemakerruntime` | `~> 1` | Calling a SageMaker endpoint |

A missing or unsupported optional gem raises `Ltr::MissingDependencyError` when its feature runs. The error gives the `Gemfile` line to add. A host that supplies its own S3 client through `s3_client_builder` does not need the default S3 client.

`require "ltr"` loads only the ActiveSupport core extensions that the gem uses. A host that needs another extension must require it itself.

## Configure the gem

Copy `lib/ltr/configuration/example_config.yml` into your app and set the pipeline values as [Config](config.md) describes. The gem does not load that file unless you pass its path.

`Ltr.configure` sets the host settings that every pipeline shares. The gem has a default for each of the five settings below, so set only the ones your app needs. `Ltr.reset_config!` restores all of them to their defaults.

| Setting | Default | Change it when |
|---|---|---|
| `root` | `Dir.pwd`. A relative value is made absolute when you set it. | Your app does not start from the folder that holds its config files. A relative config path, `deploy.local_path` and `dataset_aggregation.staging_root` start at `root`. |
| `logger` | `Rails.logger` when Rails is loaded, otherwise a `Logger` on stdout | You want the gem's log lines to go to another logger. |
| `s3_client_builder` | Not set. The gem builds one `Aws::S3::Client` and reuses it. | You need your own S3 client, for example one per region. The gem calls the builder each time it needs a client. |
| `opensearch_connect_options_builder` | Not set. The gem builds one host from the URL with a 20 second request timeout and a 60 second open timeout. | Your OpenSearch client needs other options. The builder gets the URL, username and password and returns the hash for `OpenSearch::Client.new`. |
| `error_reporter` | `nil`, so errors are not reported | You want the feature store errors to go to an error tracker. The gem calls it with the error and a context hash, then raises the original error again. |

`root` does not change `training.modelling_dataset_path`. A relative dataset path starts at the process's working directory.

## Build the loader for Ltr::Ubi

Pass an `Ltr::ConfigLoader` as `config:` on each `Ltr::Ubi.query` and `Ltr::Ubi.event` call. The gem keeps no global loader. A missing `config:` or a value that is not an `Ltr::ConfigLoader` raises `ArgumentError`.

Build the loader from the same base file and override file that the model's pipeline uses. The override file is deep-merged over the base file, so it only holds the values that differ for one variant, such as a region, a user group or an app. [Config](config.md#how-a-file-is-loaded) explains the merge and the validation.

In the example below, a host has one base file for its catalog search and one override file for its US users. The loader reads both files as soon as it is built, so a missing file raises `Ltr::ConfigurationError` at that point. A relative path starts at `Ltr.config.root`.

```ruby
CATALOG_US_LTR = Ltr::ConfigLoader.new(
  base_config_path: "config/ltr/catalog/config_base.yml",
  override_config_path: "config/ltr/catalog/us_catalog_config.yml",
)
```

`Ltr::Ubi` uses the loader to name the fields of its documents. The pipeline reads the same three `dataset_builder` keys back by those names, which is why both must come from the same files. [Logging UBI documents](ubi-logging.md#renaming-the-keys) shows how to rename them.

| Config key | Default | Field it names |
|---|---|---|
| `dataset_builder.query_id_field` | `query_id` | The query id in query and event documents |
| `dataset_builder.doc_id_field` | `doc_id` | The doc id in `event_attributes` |
| `dataset_builder.hit_ids_field` | `query_response_hit_ids` | The ordered list of document ids in a query document |

### One host, two models

A host with several models builds one loader for each model. In the example below, the query ids and document ids are made up. Each call uses the loader of the model that will train on that search.

```ruby
CATALOG_LTR = Ltr::ConfigLoader.new(
  base_config_path: "config/ltr/catalog/config_base.yml",
  override_config_path: "config/ltr/catalog/us_catalog_config.yml",
)
AUTOCOMPLETE_LTR = Ltr::ConfigLoader.new(
  base_config_path: "config/ltr/autocomplete/config_base.yml",
  override_config_path: "config/ltr/autocomplete/us_autocomplete_config.yml",
)

Ltr::Ubi.event(config: CATALOG_LTR, query_id: "q1", action_name: "view", doc_id: "prodA", timestamp: Time.now)
Ltr::Ubi.event(config: AUTOCOMPLETE_LTR, query_id: "q2", action_name: "view", doc_id: "itemA", timestamp: Time.now)
```

## Set up the services

The services you need depend on where you store data and serve the model. The table shows what each service does.

| Service | Used for |
|---|---|
| OpenSearch | The UBI query and event indices that the dataset pipeline reads |
| S3 | Datasets and serving files when their path starts with `s3://`, and the SageMaker model package |
| SSM Parameter Store | Chosen features and hyperparameters when `ssm.enabled` is `true` |
| SageMaker | Deploying a model to an endpoint and calling that endpoint |

The default S3 client and the SSM and SageMaker Runtime clients use the [AWS SDK for Ruby](https://docs.aws.amazon.com/sdk-for-ruby/v3/developer-guide/credential-providers.html) defaults for credentials and region. The SageMaker deployer uses `training.s3_region` for its region. [Run the pipelines from a host app](host-run-pipelines.md#aws-resources) covers the resources. [Run the pipelines on AWS](run-on-aws.md#before-you-start) shows how to set them up.

## Set the environment variables

The rake tasks read `LTR_CONFIG`. The other variables in the table are read by ERB in `lib/ltr/configuration/example_config.yml`. They apply to a config copied from that file, unless you change its ERB.

| Variable | What it sets | Rule |
|---|---|---|
| `LTR_CONFIG` | Base config path for the rake tasks | See [Pass the config paths](rake-tasks.md#pass-the-config-paths) for how it combines with task arguments. |
| `LTR_NTHREAD` | `training.nthread` | The example uses `4` when the variable is unset. |
| `OPENSEARCH_URL` | `ubi_data_loader.opensearch.url` | The UBI loader needs a URL. |
| `OPENSEARCH_USERNAME`, `OPENSEARCH_PASSWORD` | `ubi_data_loader.opensearch.username`, `ubi_data_loader.opensearch.password` | Passed to the OpenSearch options builder. |
| `SAGEMAKER_BUCKET` | `deploy.sagemaker_bucket` | Required when `deploy.enabled` is `true`. |
| `SAGEMAKER_EXECUTION_ROLE` | `deploy.execution_role` | Required when `deploy.enabled` is `true`. |

## Next steps

- Log searches and user actions with [Logging UBI documents](ubi-logging.md).
- Run the pipelines with [Rake tasks](rake-tasks.md) or [from Ruby](host-run-pipelines.md#run-the-pipelines-from-ruby).
- Send search results to the model as [Inference](inference.md) describes. [Features](features.md) lists the values the host sends.
