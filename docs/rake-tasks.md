# Rake tasks

This page explains how to load and run the gem's [Rake](https://github.com/ruby/rake) tasks with a pipeline config.

## Glossary

| Term | Meaning |
|---|---|
| Feature | A named number that describes one candidate, such as `bm25_name` or `purchase_count`. For each candidate, the model reads one value for each feature it uses. |
| Host app | The app that runs the search in OpenSearch, logs it to UBI and calls the gem to rerank the results. |
| Hyperparameter | A training setting that the model does not learn from the data, such as `max_depth` or `learning_rate`. The config keeps them under `model.hyperparameters`. `ltr:optimize` searches for better values. |
| Pipeline | One of the three entry points: dataset, optimize and modelling. None of them calls another. |

## Run the tasks in order

Run `ltr:aggregate`, then `ltr:optimize`, then `ltr:train`.

| Task | Action |
|---|---|
| `ltr:aggregate` | Builds and saves the dataset. |
| `ltr:optimize` | Reads the dataset and chooses features and hyperparameters. See [Optimization](optimization.md). |
| `ltr:train` | Reads the dataset, trains and evaluates the model, then deploys it when the configured conditions are met. See [Deploy](config.md#deploy). |

[Features](features.md#which-features-the-model-reads) explains which feature list training reads.

## Load the tasks

For a Rails host app, create `lib/tasks/ltr.rake` with this line:

```ruby
load "ltr/tasks/ltr.rake"
```

Rails loads every `lib/tasks/*.rake` file when you run `rake`. Bundler has already required the gem.

For a plain Ruby host app without Rails, add these lines to its `Rakefile`:

```ruby
require "bundler/setup"
require "ltr"
load "ltr/tasks/ltr.rake"
```

Run `bundle exec rake -T ltr` to list the three tasks. This checks that the tasks are loaded, not that the gem is loaded.

Before it runs, each task runs the host app's `:environment` rake task, if the app has one. Rails apps have one. It loads the Rails app, including the files in `config/initializers/`. So any enricher that an initializer registers is ready before the task starts. A plain Ruby app has no `:environment` task, so the task skips this step.

## Pass the config paths

Pass the base config path and an optional override path as task arguments: `ltr:train[base_path,override_path]`. The `LTR_CONFIG` environment variable can hold the base path. [Config](config.md#how-a-config-file-is-loaded) explains how the files are merged.

`LTR_CONFIG` is used only when you pass fewer than two arguments. A blank argument or blank `LTR_CONFIG` counts as not given. The paths below are made up. These commands assume `LTR_CONFIG` is not set unless the command sets it.

| Command | Base config | Override config |
|---|---|---|
| `bundle exec rake "ltr:train[config/ltr/catalog/base.yml,config/ltr/catalog/us_east.yml]"` | `config/ltr/catalog/base.yml` | `config/ltr/catalog/us_east.yml` |
| `bundle exec rake "ltr:train[config/ltr/catalog/base.yml]"` | `config/ltr/catalog/base.yml` | None |
| `LTR_CONFIG=config/ltr/catalog/base.yml bundle exec rake "ltr:train[config/ltr/catalog/us_east.yml]"` | `config/ltr/catalog/base.yml` | `config/ltr/catalog/us_east.yml` |
| `LTR_CONFIG=config/ltr/catalog/base.yml bundle exec rake "ltr:train"` | `config/ltr/catalog/base.yml` | None |
| `bundle exec rake "ltr:train"` | Raises `ArgumentError` | None |

Use a shared base for two overrides:

```bash
bundle exec rake "ltr:aggregate[config/ltr/catalog/base.yml,config/ltr/catalog/us_east.yml]"
bundle exec rake "ltr:aggregate[config/ltr/catalog/base.yml,config/ltr/catalog/us_west.yml]"
```

Run all three tasks for one model:

```bash
bundle exec rake "ltr:aggregate[config/ltr/catalog/base.yml,config/ltr/catalog/us_east.yml]"
bundle exec rake "ltr:optimize[config/ltr/catalog/base.yml,config/ltr/catalog/us_east.yml]"
bundle exec rake "ltr:train[config/ltr/catalog/base.yml,config/ltr/catalog/us_east.yml]"
```

A Kubernetes cron job can pass both paths in `args`:

```yaml
- name: ltr-aggregate-us-east
  schedule: 0 6 * * *
  args: [bundle, exec, rake, "ltr:aggregate[config/ltr/catalog/base.yml,config/ltr/catalog/us_east.yml]"]
```

A relative path starts at `Ltr.config.root`, which defaults to the current directory. `ltr:optimize` writes its chosen values to the override file when present, or the base file otherwise.
