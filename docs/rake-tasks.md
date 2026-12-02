# Rake tasks

Use these tasks to run the pipelines by hand or on a schedule.

| Task | Runs |
|---|---|
| `ltr:aggregate` | the dataset aggregation pipeline |
| `ltr:optimize` | feature selection and the hyperparameter search. See [Optimization](optimization.md) |
| `ltr:train` | the training pipeline, then the SageMaker deploy when its gate passes, and the local deploy when `deploy.local` is `true` and the same minimum is met |

## Run the tasks in order

Run `ltr:aggregate`, then `ltr:optimize`, then `ltr:train`. Each task reads what the one before it wrote. See [How it works](../README.md#how-it-works).

`ltr:train` does not run `ltr:optimize`. `ltr:optimize` writes the chosen features and hyperparameters into the config file. If you run `ltr:train` first, it trains on what the config lists now. That is `search_time_features`, the features `feature_engineering` derives from them, `feature_store.features`, and `model.hyperparameters`. Those are your starting values, not the chosen ones. The model still trains, but it may use more features than the optimizer would keep.

If the config already has `optimized_features` from an earlier `ltr:optimize` run, `ltr:train` uses that earlier list instead. It is not your starting values.

When `ssm.enabled` is `true`, `ltr:train` reads the features and hyperparameters from SSM, not from the config file. On a fresh setup nothing is in SSM until `ltr:optimize` has written it. So `ltr:train` fails with `Aws::SSM::Errors::ParameterNotFound`.

## Load the tasks

Load the task file from the host app's `Rakefile` or from a `lib/tasks/*.rake` file. `load` searches `$LOAD_PATH`, so you don't need the gem's path:

```ruby
load "ltr/tasks/ltr.rake"
```

When the Rakefile defines an `:environment` task, as Rails does, each task runs it first. So in a Rails app the host's initializers and enrichers are loaded before the pipeline starts.

## Pass the config paths

Each task takes two arguments, `base_config` and `override_config`. The environment variable `LTR_CONFIG` can also hold the base path.

```bash
# one config
bin/rails "ltr:train[config/ltr/catalog.yml]"
# one config, from the env
LTR_CONFIG=config/ltr/catalog.yml bin/rails ltr:train
# env base + override
LTR_CONFIG=config/ltr/base.yml bin/rails "ltr:train[config/ltr/catalog.yml]"
# base + override
bin/rails "ltr:train[config/ltr/base.yml,config/ltr/catalog.yml]"
```

| Arguments | `LTR_CONFIG` | Base | Override |
|---|---|---|---|
| one | unset | the argument | none |
| none | set | `LTR_CONFIG` | none |
| one | set | `LTR_CONFIG` | the argument |
| two | ignored | first argument | second argument |
| none | unset | raises `ArgumentError` | |

A blank argument counts as absent. When `LTR_CONFIG` is set, a single argument becomes the override, so unset `LTR_CONFIG` to run on one file.

A relative path is joined to `Ltr.config.root`, which defaults to the current directory. The gem's own `example_config.yml` is never loaded unless you pass its path.

A config with no override has to be complete on its own. An override is deep-merged over the base. See [How a file is loaded](config.md#how-a-file-is-loaded).

`ltr:optimize` rewrites the override file when there is one, else the base file. [What gets written back](optimization.md#what-gets-written-back) lists the sections it rewrites.

## What each task logs

Each task logs through `Ltr.config.logger`. See [Host integration](host-integration.md) for its default. The task's own lines start with the task name, such as `ltr:train`. The pipeline's progress lines between them have no prefix. The first task line names the base and override config paths. After the run, each task logs a summary:

| Task | Summary lines |
|---|---|
| `ltr:aggregate` | the row count and the dataset path |
| `ltr:optimize` | the chosen search-time features, the chosen feature-store features and the hyperparameters |
| `ltr:train` | the evaluation metrics, then the outcome and reason of the SageMaker deploy and of the local deploy |

## When a task fails

A task exits non-zero when the pipeline raises. It also fails before the pipeline starts in this case:

| Cause | Error |
|---|---|
| No config path is given | `ArgumentError` |

A config that fails to load also stops the task. See [How a file is loaded](config.md#how-a-file-is-loaded) and [Errors](errors.md).

For a full schedule on AWS, see [Retrain on a schedule](run-on-aws.md#retrain-on-a-schedule). The tasks call `Ltr::PipelineTask`, which is internal. See [Internal](public-api.md#internal).
