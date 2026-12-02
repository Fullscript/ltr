# LTR

[![Gem Version](https://img.shields.io/gem/v/ltr)](https://rubygems.org/gems/ltr)
[![License](https://img.shields.io/github/license/fullscript/ltr)](LICENSE)
[![Ruby](https://img.shields.io/badge/ruby-%3E%3D%203.3-red)](ltr.gemspec)

Learning-to-rank (LTR) pipelines for search result reranking. Use it when your search engine (e.g. an OpenSearch index) finds the right results but puts them in a suboptimal order. The gem learns a better order from your users' queries and clicks. It covers the whole model lifecycle: building a training dataset from users' search data, picking optimal features and hyperparameters, training an XGBoost ranking model, deploying it, and reranking results.

## Prerequisites

- OpenSearch with UBI data. The gem reads the `ubi_queries` and `ubi_events` indices. `ubi_data_loader.index` sets the names. See [UBI documents](docs/ubi-documents.md#required-field-types).
- AWS (S3, SSM and SageMaker) to run in the cloud. You can skip AWS and run everything on your machine.

Dataset aggregation reads User Behavior Insights (UBI) data from OpenSearch. Training and inference work with results from any search engine.

## Installation

Add to your Gemfile:

```ruby
gem "ltr"
```

GCC 15 and newer need a flag to build `numo-narray` 0.9.2.1, a dependency of `ltr`.
For `gem install`, run `gem install numo-narray -v 0.9.2.1 -- --with-cflags="-std=gnu17"` first.
For Bundler, run `bundle config set --local build.numo-narray --with-cflags=-std=gnu17` in your project before `bundle install`.
GCC 14 and macOS need no flag.

XGBoost needs the OpenMP library at runtime. On macOS, run `brew install libomp`. On Debian and Ubuntu, install `libgomp1` if Ruby fails with a `libgomp` load error.

Some gems are optional. Add the ones your features need to your Gemfile. If one is missing or outside its version range, the call that needs it raises `Ltr::MissingDependencyError`. The message gives the Gemfile line to add.

| Gemfile line | Needed for |
|---|---|
| `gem "opensearch-ruby", ">= 4.0.0.pre.beta.5", "< 5.a"` | Building a dataset from UBI data. The loader reads the UBI events and queries from OpenSearch. |
| `gem "sqlite3", "~> 2.0"` | The `sqlite` aggregation engine. A host that sets `dataset_builder.aggregation_engine` to `sqlite` must add it. |
| `gem "aws-sdk-s3", "~> 1"` | Reading or writing datasets on S3, uploading SageMaker model archives, and the default S3 client |
| `gem "aws-sdk-ssm", "~> 1"` | SSM parameters (`ssm.enabled`) |
| `gem "aws-sdk-sagemaker", "~> 1"` | Deploying a model to a SageMaker endpoint |
| `gem "aws-sdk-sagemakerruntime", "~> 1"` | Reranking through a SageMaker endpoint |

## Supported versions

| Dependency | Version |
|---|---|
| Ruby | `>= 3.3` |
| ActiveSupport | `>= 7.0, < 9` |
| `xgb` | `>= 0.11, < 0.12.2` |
| OpenSearch | Tested with `2.19`. Other versions are untested. See [Run the pipelines locally](docs/run-locally.md). |

## Run it

Start with the path that needs no AWS account.

- [Run the pipelines locally](docs/run-locally.md): train and use a model on a laptop with Docker.
- [Run the pipelines on AWS](docs/run-on-aws.md): use S3, SSM and a SageMaker endpoint.

## How it works

Four steps run in order. Each one reads what the step before it wrote.

```text
UBI queries and events (OpenSearch)
  -> aggregate : writes a labelled dataset (CSV, local or S3) and its .serving.json file
  -> optimize  : reads the dataset, writes the optimized features and hyperparameters to the config file, and to SSM when `ssm.enabled`
  -> train     : reads the dataset and the config, writes a model (local file or SageMaker endpoint)
  -> infer     : reads the model and a payload, returns the items with a score
```

Run `ltr:optimize` before `ltr:train`. `ltr:train` does not run it. If you train first, it trains on the features and hyperparameters that the config lists now, which are the starting values and not the chosen ones. See [Rake tasks](docs/rake-tasks.md#run-the-tasks-in-order) for the SSM case and the earlier `optimized_features` case.

Both local and SageMaker deploys need the [`.serving.json` file](docs/model-files.md#dataset-serving-file) next to the dataset.

The first three steps are entry points that share one `Ltr::ConfigLoader` configuration:

| Pipeline | Entry point | What it does |
|---|---|---|
| Dataset aggregation | `Ltr::DatasetAggregation::DatasetPipeline.call(config)` | Loads UBI queries/events from OpenSearch, builds a labelled dataset, optionally enriches it with host-app features, saves the gzipped CSV and its `.serving.json` file locally or to S3 |
| Optimization | `Ltr::Optimize::OptimizePipeline.call(config)` | Feature selection (greedy backward by default) plus Bayesian hyperparameter tuning; writes the optimized features and hyperparameters to the config file, and to SSM when `ssm.enabled`. See [Optimization](docs/optimization.md) |
| Training | `Ltr::Train::ModellingPipeline.call(config)` | Trains the XGBoost ranker, evaluates it, saves it to a local file when `deploy.local` is true, and deploys to SageMaker when enabled. Each deploy needs the metric threshold to be met |

## Quick start

Copy the gem's `example_config.yml` to `config/ltr/base.yml`:

```bash
mkdir -p config/ltr
cp "$(bundle exec gem contents ltr | grep example_config.yml)" config/ltr/base.yml
```

Then write a small override file, `config/ltr/local.yml`:

```yaml
model:
  name: my-model
  hyperparameters:
    objective: rank:ndcg
search_time_features:
  - relevancy
  - bm25_name
feature_store:
  features:
    - view_count
ubi_data_loader:
  opensearch:
    url: <%= ENV.fetch("OPENSEARCH_URL", "http://localhost:9200") %>
deploy:
  enabled: false
  local: true
```

The override is merged over the base file. `deploy.metric` and `deploy.minimum_metric_value` come from `base.yml`. `deploy.local: true` needs both. [Config](docs/config.md) lists every key.

The override holds `model.hyperparameters`, `search_time_features` and `feature_store.features` on purpose. `Optimize::UpdateConfig` rewrites those three sections in this file. It adds a section that is missing, and `optimized_features` too.

Set the gem up once, for example in `config/initializers/ltr.rb`:

```ruby
Ltr.configure do |config|
  config.root = Rails.root.to_s
end
```

`config.root` is the base for relative config paths. It defaults to `Dir.pwd`. A relative value is expanded to an absolute path when you set it. [Host integration](docs/host-integration.md) lists every setting.

`Ltr::Ubi.query` and `Ltr::Ubi.event` take the model's loader on each call, as `config:`.

Before `Ltr::DatasetAggregation::DatasetPipeline.call(config)`, the two UBI indices (`ubi_queries` and `ubi_events` in the example config) must exist with their mappings. [Create the UBI indices](docs/run-locally.md#create-the-ubi-indices) has the commands. [UBI documents](docs/ubi-documents.md) describes the fields.

Run the pipelines:

```ruby
require "ltr"

config = Ltr::ConfigLoader.new(base_config_path: "config/ltr/base.yml", override_config_path: "config/ltr/local.yml")

Ltr::DatasetAggregation::DatasetPipeline.call(config)
Ltr::Optimize::OptimizePipeline.call(config)
Ltr::Train::ModellingPipeline.call(config)

payload = [
  {id: "doc1", fields: [{name: "bm25_name", value: 0.9}, {name: "relevancy", value: 12.1}]},
  {id: "doc2", fields: [{name: "bm25_name", value: 0.7}, {name: "relevancy", value: 8.4}]}
]
Ltr::Inference::Base.call(payload, config)
```

With `deploy.local: true`, `Inference::Base` uses the local model. The SageMaker payload and the item fields are in [Data contracts](docs/inference.md#inference-request).

The config file is evaluated as ERB, so it can run code. Only load config files you trust.

## Documentation

- [Config](docs/config.md): every key in the pipeline config.
- [Host integration](docs/host-integration.md): set up `Ltr.configure`, build the loader for `Ltr::Ubi`, and set the environment variables.
- [Run the pipelines from a host app](docs/host-run-pipelines.md): AWS resources, pipeline calls from Ruby and deployment results.
- [Public API](docs/public-api.md): the entry points that stay stable between releases.
- [Rake tasks](docs/rake-tasks.md): run the pipelines on a schedule.
- [Label transformers](docs/label-transformers.md): customize how the pipeline labels an `Ltr::Data::RowStore`.
- [Dataset enrichers](docs/dataset-enrichers.md) and [Logging UBI documents](docs/ubi-logging.md): add host features and log search activity.
- [Architecture](ARCHITECTURE.md): how the gem is built inside.

The full list is in [docs/index.md](docs/index.md).

## Versioning

The gem follows [semantic versioning](https://semver.org/). The [changelog](CHANGELOG.md) marks a breaking change with a `**Breaking:**` prefix. While the version is `0.x`, a minor release can break the API.

## Development

XGBoost needs OpenMP. See [Installation](#installation).

The specs stub AWS and OpenSearch. They need no Docker and no running OpenSearch.

```bash
bundle install
bundle exec rspec     # run the test suite
bundle exec rubocop   # style checks (standard rules plus .rubocop.yml)
bundle exec rake yard # build the API docs into doc/
```

`bundle exec rake` runs the specs and rubocop. See [CONTRIBUTING.md](CONTRIBUTING.md) to propose a change.

## License

Released under the [MIT License](LICENSE).
