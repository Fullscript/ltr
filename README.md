# LTR

[![Gem Version](https://img.shields.io/gem/v/ltr)](https://rubygems.org/gems/ltr)
[![License](https://img.shields.io/github/license/fullscript/ltr)](LICENSE)
[![Ruby](https://img.shields.io/badge/ruby-%3E%3D%203.3-red)](ltr.gemspec)

Learning-to-rank (LTR) pipelines reorder search results using a model trained on user behaviour, such as queries and clicks. Use it when a search engine, such as an OpenSearch index, finds the right results but ranks them in a poor order.
## Prerequisites

- OpenSearch with User Behavior Insights (UBI) data for dataset aggregation. See [UBI documents](docs/ubi-documents.md#required-field-types).
- AWS services (S3, SSM and SageMaker) for the cloud setup. The local setup needs no AWS account.

Training and inference work with results from any search engine.

## Installation

Add the gem to your `Gemfile`:

```ruby
gem "ltr"
```

| Need | When | Fix |
|---|---|---|
| `numo-narray` 0.9.2.1 build flag | GCC 15 or newer builds it | Run `bundle config set --local build.numo-narray --with-cflags=-std=gnu17` before `bundle install`, or `gem install numo-narray -v 0.9.2.1 -- --with-cflags="-std=gnu17"` before `gem install`. |
| OpenMP | XGBoost runs | Run `brew install libomp` on macOS, or install `libgomp1` on Debian and Ubuntu. |

Optional gems: add a line from this table for each feature you use. A call that needs a missing gem raises `Ltr::MissingDependencyError`, and its message gives the line to add.

| Gemfile line | Needed for |
|---|---|
| `gem "opensearch-ruby", ">= 4.0.0.pre.beta.5", "< 5.a"` | Reading UBI queries and events from OpenSearch to build a dataset. |
| `gem "sqlite3", "~> 2.0"` | The `sqlite` aggregation engine, selected by setting `dataset_builder.aggregation_engine` to `sqlite`. It stages queries and events on disk for pulls that do not fit in memory. See [Aggregation engines](docs/aggregation-engines.md). |
| `gem "aws-sdk-s3", "~> 1"` | Reading or writing datasets on S3, uploading SageMaker model archives and using the default S3 client. |
| `gem "aws-sdk-ssm", "~> 1"` | Reading and writing SSM parameters when `ssm.enabled` is `true`. |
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

Start with the local setup. It needs no AWS account.

- [Run the pipelines locally](docs/run-locally.md): train and use a model on a laptop with Docker.
- [Run the pipelines on AWS](docs/run-on-aws.md): use S3, SSM and a SageMaker endpoint.

## How it works

The gem needs UBI queries and events from OpenSearch: what users searched for and what they clicked. It builds a labelled dataset, picks features and hyperparameters, and trains an XGBoost ranking model. It uses the model to rerank search results.

The steps run in order, and each step reads what the step before it wrote. Their entry points share one `Ltr::ConfigLoader` configuration:

| Pipeline | Entry point | What it does |
|---|---|---|
| Dataset aggregation | `Ltr::DatasetAggregation::DatasetPipeline.call(config)` | Loads UBI queries and events from OpenSearch and builds a labelled dataset. It can add host-app features. It saves the gzipped CSV and its `.serving.json` file locally or to S3. |
| Optimization | `Ltr::Optimize::OptimizePipeline.call(config)` | Selects features and tunes hyperparameters with a Bayesian search. The example config uses `greedy_backward` feature selection. It writes the results to the config file and, when `ssm.enabled` is `true`, to SSM. See [Optimization](docs/optimization.md). |
| Training | `Ltr::Train::ModellingPipeline.call(config)` | Trains and evaluates the XGBoost ranker. It saves a local model when `deploy.local` is `true` and deploys to SageMaker when `deploy.enabled` is `true`. Each deploy also needs the metric threshold to be met. |
| Inference | `Ltr::Inference::Base.call(payload, config)` | Scores the items in a payload with the trained model and returns them with a score. See [Inference](docs/inference.md). |

## Quick start

Copy the gem's `example_config.yml` to `config/ltr/base.yml`:

```bash
mkdir -p config/ltr
cp "$(bundle exec gem contents ltr | grep example_config.yml)" config/ltr/base.yml
```

Create an override file at `config/ltr/local.yml`. [Config](docs/config.md) lists the keys:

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

The gem evaluates config files as ERB, which can run code. Only load config files you trust.

Configure the gem once. [Host integration](docs/host-integration.md) lists the settings:

```ruby
Ltr.configure do |config|
  config.root = Rails.root.to_s
end
```

The [two UBI indices](docs/run-locally.md#create-the-ubi-indices) must exist with their mappings before aggregation runs.

Run the pipelines and rerank a payload. [Inference](docs/inference.md) describes the payload fields:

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

## Documentation

- [Config](docs/config.md): pipeline config keys.
- [Host integration](docs/host-integration.md): `Ltr.configure`, the loader for `Ltr::Ubi` and environment variables.
- [Rake tasks](docs/rake-tasks.md): running the pipelines on a schedule.
- [Label transformers](docs/label-transformers.md): custom labels for an `Ltr::Data::RowStore`.
- [Dataset enrichers](docs/dataset-enrichers.md) and [UBI logging](docs/ubi-logging.md): host features and search activity logging.
- [Architecture](ARCHITECTURE.md): the gem's internal design.

The full list is in [docs/index.md](docs/index.md).

## Versioning

The gem follows [semantic versioning](https://semver.org/). The [changelog](CHANGELOG.md) marks breaking changes with a `**Breaking:**` prefix. A minor release can break the API while the version is `0.x`.

## Development

See [Installation](#installation) for OpenMP setup.

The specs stub AWS and OpenSearch. They need neither Docker nor a running OpenSearch instance.

```bash
bundle install
bundle exec rspec     # run the test suite
bundle exec rubocop   # style checks (standard rules plus .rubocop.yml)
bundle exec rake yard # build the API docs into doc/
```

`bundle exec rake` runs the specs and RuboCop. See [CONTRIBUTING.md](CONTRIBUTING.md) to propose a change.

## License

Released under the [MIT License](LICENSE).
