# Config

Every key the gem reads from the pipeline YAML.

The gem ships `lib/ltr/configuration/example_config.yml` as a template.
Copy it into your app and edit the copy.
The gem never loads it as a base file.

This page lists keys, types, and what happens when a key is missing.
It does not explain the ranking math.
For that, see [Features](features.md), [Labels from behavior](labels-from-behavior.md), and [Metrics](metrics.md).

Contents:

1. [How a file is loaded](#how-a-file-is-loaded)
2. [Top-level name](#top-level-name)
3. [seed](#seed)
4. [model](#model)
5. [training](#training)
6. [search_time_features](#search_time_features)
7. [feature_engineering](#feature_engineering)
8. [feature_store](#feature_store)
9. [feature_transformations](#feature_transformations)
10. [evaluation](#evaluation)
11. [optimization](#optimization)
12. [ubi_data_loader](#ubi_data_loader)
13. [dataset_builder](#dataset_builder)
14. [dataset_aggregation](#dataset_aggregation)
15. [dataset_enricher](#dataset_enricher)
16. [label_transformer](#label_transformer)
17. [deploy](#deploy)
18. [inference](#inference)
19. [ssm](#ssm)

## How a file is loaded

`Ltr::ConfigLoader` reads the base file in `lib/ltr/configuration/config_loader.rb`.
It runs the file as ERB first.
`<%= ENV["OPENSEARCH_URL"] %>` is legal.
It then parses the result as YAML.
An unquoted date loads as a `Date` and an unquoted timestamp loads as a `Time`.
Quote a value to keep it a string.
No key the gem reads is a date today.

The table shows how each key in an override file merges into the base file.

| Case | Merged value |
|---|---|
| A key is in both files and the override gives it no value or `~` | The base value stays. For example, `seed: ~` keeps an existing base `seed`. |
| A key is only in the override | The override adds the key, even if its value is null. |
| Both values are hashes | The hashes merge key by key using these same rules. |
| Any other value for a key in both files | The override value replaces the base value, including when it is a list. Use `[]` to empty a list or `false` to turn off a boolean setting. |

`Ltr::ConfigValidator` then checks the merged hash.
A bad value raises `Ltr::ConfigurationError` at load.
A key the gem does not know logs a warning and the load goes on.
The warning names the key path, for example ``Unknown config key `ssm.enable` ``.
The check skips the contents of `model.hyperparameters`, `optimization.hyperparameter_search_space` and `dataset_builder.split_ratios`.
It also skips `label_transformer` when `class` is not an `Ltr::DatasetAggregation::` transformer, because a custom transformer reads its own keys.
`validate: false` skips both checks.
A missing top-level section is skipped by the validator.
The pipeline that needs that section raises later.
Pass `validate: false` to `ConfigLoader.new` to skip the validator.
`validate: false` does not skip `FeatureEngineering.validate_methods!`. `reload!` still runs it, so an unknown `feature_engineering` method still raises `ArgumentError`.

`Ltr::ConfigLoader.new` needs `base_config_path:`. It has no default path.
`override_config_path:` is optional. `validate:` defaults to `true`.
`reload!` and `save!` are instance methods. `reload!` reads the files again. Both `new` and `reload!` raise `Ltr::ConfigurationError` when a config file is missing or cannot be loaded. `save!` writes the keys the writers changed to `writable_config_path`.
The gem keeps no global loader. Pass a loader to `Ltr::Ubi` as `config:`. See [Host integration](host-integration.md#one-host-two-models).

### Change the config from Ruby

`OptimizePipeline` uses four writers to put its results on the loader. They change the loader in memory only.

| Writer | Sets | Needs |
|---|---|---|
| `hyperparameters=` | `model.hyperparameters` | the `model` section |
| `search_time_features=` | `search_time_features` | nothing. It creates the key. |
| `feature_store_features=` | `feature_store.features` | the `feature_store` section |
| `optimized_features=` | `optimized_features` | nothing. It creates the key. |

`hyperparameters=` and `feature_store_features=` raise `NoMethodError` when their section is missing, because they index into `nil`. They do not validate the value.

`save!` writes only the keys that the writers changed to `writable_config_path`. That is the override file when there is one, else the base file. It edits the text of that file with `Ltr::Optimize::UpdateConfig`, so it does not run ERB and does not parse the file. ERB tags, other keys and comments outside the changed sections stay as they were. A changed section is written whole from the value you set. ERB tags inside it are lost, and values read from the loader are written already resolved. So a value copied from the base, such as `hyperparameters.merge(...)`, ends up in the override file. A changed key the file does not have is added. A nested key goes under its parent key, and the parent is added when it is missing. `reload!` also forgets the changed keys, so a later `save!` writes nothing. A `save!` with no changed keys does not touch the file.

`hyperparameters=` converts the keys to strings. So `save!` writes `max_depth: 9`, and `ConfigLoader` loads it again. `OptimizePipeline.call(loader)` calls `save!` itself, so a `save!` after it writes nothing.

`save!` and the four writers are part of the [public API](public-api.md), as `ConfigLoader` accessors. `OptimizePipeline` calls `save!`, which uses `Ltr::Optimize::UpdateConfig` (`lib/ltr/optimize/update_config.rb`). That class rewrites the file by line pattern, not by YAML. These are its rules and known limitations of the current code.

- It matches `search_time_features:` and `optimized_features:` at column 0, and the two-space keys `  features:` and `  hyperparameters:`.
- The `features:` and `hyperparameters:` patterns match under any top-level section.
- After a matched key it drops the lines under it. Those are the lines indented deeper than the key, blank lines, and list items at the key's own indent.
- The first other line ends the section. A sibling key after `features:` or `hyperparameters:`, such as `include_in_deployment: true`, is kept. So is a comment right before it.
- A list at the key's own indent is replaced too (column 0 for `search_time_features`). Psych writes that layout, so `ltr:optimize` works on a file that Psych wrote.
- A comment belongs to the section when the next line that is not blank or a comment does. A comment before a line outside the section stays where it is.
- The comments in the section are kept. They are written right after the key, before the new content, in their original order.
- Exactly one blank line follows a replaced section, even when the file had none.
- A missing section is added: a top-level key at the end of the file, and a nested key right under its parent key.
- A parent key with a comment on its line, such as `model:  # tuned`, is found. A parent with a value on the same line, such as `model: {}`, raises `Ltr::ConfigurationError`. A parent whose children are not indented by two spaces raises `Ltr::ConfigurationError`.
- It leaves a key that has a value or comment on the same line, such as `hyperparameters:  # tuned`.
- It replaces a one-line list or hash, such as `search_time_features: [a]` or `features: []`. It leaves a flow list that spans lines.
- It writes a hyperparameter string bare only when it has no space and reloads as itself. Any other string is written as a double-quoted JSON string.
- It writes hyperparameter keys bare. List items follow the same string rule as hyperparameter values.
- An empty or nil list is written as `key: []`, and empty hyperparameters as `hyperparameters: {}`.
- A hyperparameter value that is a hash or an array raises `Ltr::ConfigurationError` that names the key.

For the terms used here, see the [Glossary](glossary.md).
To change the gem, see [Contributing](../CONTRIBUTING.md).

The rake tasks `ltr:aggregate`, `ltr:optimize`, and `ltr:train` do not open the shipped file by themselves.
Each task needs a path.
See `lib/ltr/support/pipeline_task.rb`.

In the tables below, "Missing" gives the fallback for a key that is absent from the merged config.
Many settings also use the same fallback when the key is present with a null value. For example, `search_time_features: ~` uses `[]`.
Some settings use their default only when the key is absent. These are examples, not a full list.
Examples are `optimization.iterations`, `optimization.n_init`, `optimization.bayesian_optimizer.noise_variance`, `label_transformer.groups` and the `inference.sagemaker` settings.
Do not set them to null.
The optimizer validation rejects a null `optimization.iterations`, `optimization.n_init` or `optimization.bayesian_optimizer.noise_variance`.
The per-query k-means transformer rejects a null `label_transformer.groups` with `Ltr::ConfigurationError`.
A null `inference` section is read as `{}`, so the defaults still apply.
A null `inference.sagemaker.open_timeout` or `inference.sagemaker.read_timeout` passes `nil` to the AWS client.
A null `inference.sagemaker` section raises `NoMethodError`, because `lib/ltr/inference/sagemaker_client.rb` calls `fetch` on it.
For a present null that validation rejects, see the `seed` row.
The tables list the shipped value when it differs from the fallback.

The Ruby writers raise `ArgumentError` for a `nil` hyperparameter value before they write any file, so write `false` to clear it.

## Top-level name

| Key | Type | Missing | What it does |
|---|---|---|---|
| `name` | string | `nil` | `ConfigLoader#name` returns it. No pipeline in this gem branches on it. The shipped file does not set it. |

## seed

| Key | Type | Missing | What it does |
|---|---|---|---|
| `seed` | integer | `1967` | Seeds the query shuffle before the split, negative downsampling on both engines, the hyperparameter search, and XGBoost in every training and trial. With validation on, `seed` must be an integer if it is present after the merge. A null value, a string or a float raises `Ltr::ConfigurationError` at load. With `validate: false`, a null `seed` uses `1967`. A different `seed` can select a different feature list in `ltr:optimize`, because every feature-selection trial is seeded. |

`dataset_builder.random_seed` and `optimization.random_seed` are unknown keys. Each logs an `Unknown config key` warning, and the gem ignores it.
`model.hyperparameters.seed` is replaced by the top-level `seed` before each training, with no warning.

## model

The validator requires this section's `name` when the section is present.
`type` is not checked.

| Key | Type | Missing | What it does |
|---|---|---|---|
| `model.name` | string | Load fails if the `model` section exists. | Endpoint name is `"#{model.name}-endpoint"`. Training and deploy read it. The shipped file sets `ltr-model`. |
| `model.type` | string | `nil` | No pipeline reads it or branches on it. The shipped file sets `xgboost`. |
| `model.hyperparameters` | hash | `{}` | Must be a hash when present. The whole hash is the `params` argument to `XGBoost.train` in `lib/ltr/train/xgb_trainer.rb`. |

The gem itself reads these hyperparameter keys.
They are still passed through to XGBoost as well.

| Key | Missing | What the gem does with it |
|---|---|---|
| `n_estimators` | `100` | `num_boost_round` for `XGBoost.train`. |
| `early_stopping_rounds` | no early stopping | Passed as `early_stopping_rounds`. When it is set and the best round is before the last round, the final training runs again for `best_iteration + 1` rounds with early stopping off. That second run is only `early_stopping_rounds` rounds shorter than the first, so the final training takes close to twice as long. `ltr:optimize` trials are not affected. The deployed model holds only the rounds up to the best round, so serving uses every tree in it. |
| `verbose_eval` | `false` | Log the eval metric to `Ltr.config.logger` every N rounds, where N is this value. `true` logs every round. `false` logs none. The lines reach stdout only when the logger writes there, as the default logger does outside Rails. |
| `eval_metric` | see `objective` | Decides whether XGBoost should maximize the eval metric. The metric name before `@` (a trailing `-` is ignored) must be one of `auc`, `aucpr`, `map`, `ndcg`, `pre`, `recall` to maximize. |
| `objective` | maximize when the value starts with `rank:` | Used for that same maximize flag only when `eval_metric` is blank. |
| `ndcg_exp_gain` | treated as `true` | XGBoost's default is `true`, so a missing key trains with `2^label - 1`. The shipped example config sets `false`. The reported NDCG uses the gain the booster saved, not this value. XGBoost raises on fractional labels when the gain is exponential, so set `false` for fractional labels. See [Metrics](metrics.md). |

The shipped file also sets `lambdarank_unbiased`, `learning_rate`, `max_depth`, `lambdarank_num_pair_per_sample`, `min_child_weight`, `subsample`, and `colsample_bytree`.
The gem does not read those keys. XGBoost does.
The gem passes any other key in the hash to XGBoost the same way.
The one exception is `seed`. The top-level `seed` replaces it before each training, and the training log shows the top-level value.

These are the shipped hyperparameters. See [Training objective](training-objective.md) for the ideas behind them.

| Key | Shipped value | What it does |
|---|---|---|
| `objective` | `rank:ndcg` | The LambdaMART objective that targets NDCG. |
| `eval_metric` | `ndcg@12` | The metric XGBoost reports each round and uses for early stopping. |
| `ndcg_exp_gain` | `false` | The gain of a document is its label. When `true` it is `2^label - 1`. |
| `lambdarank_num_pair_per_sample` | `12` | The gem keeps XGBoost's default `lambdarank_pair_method: topk`. Under `topk` this is a cutoff, not a sample size. Only pairs that involve the top 12 positions get a pairwise gradient. |
| `lambdarank_unbiased` | `true` | Turns on XGBoost's position-debiasing option. |
| `n_estimators` | `500` | Maximum number of boosting rounds. |
| `early_stopping_rounds` | `20` | Stop after this many rounds with no gain on the early-stopping split. |
| `verbose_eval` | `10` | Log the eval metric to the gem's logger every 10 rounds. |
| `learning_rate` | `0.1` | Scales the output of each new tree before it is added. |
| `max_depth` | `6` | Maximum depth of each tree. |
| `min_child_weight` | `1` | Minimum sum of instance weight in a leaf. XGBoost does not split a node when a child would fall below it. |
| `subsample` | `0.5` | Fraction of training rows that each tree samples. |
| `colsample_bytree` | `0.6` | Fraction of features that each tree samples. |

`training.nthread` is not a hyperparameter.
The trainer adds it onto the hash at train time.

## training

| Key | Type | Missing | What it does |
|---|---|---|---|
| `training.nthread` | integer | XGBoost keeps its own thread count. | Added onto the hyperparameter hash as `nthread` when it is set. The shipped file sets `ENV["LTR_NTHREAD"]` or `4`. |
| `training.early_stopping_split` | string | `test` | Which split XGBoost watches while training. Must be `train`, `val`, or `test` when set. If the dataset has no rows for it, training uses `test` and logs a warning. If `test` is also missing, it raises `Ltr::InvalidDatasetError`. |
| `training.modelling_dataset_path` | string | Load fails if the `training` section exists. | CSV path written by dataset aggregation and read by training. Must end in `.csv`. Aggregation writes `<path>.gz`, and training reads the `.gz` first, then the plain file. See [Modelling dataset CSV](dataset-csv.md). The shipped file sets `tmp/ltr/data/ltr_dataset.csv`. A relative path starts at `Ltr.config.root`, like `deploy.local_path`. An absolute path and an `s3://` URL stay as they are. |
| `training.s3_region` | string | `nil` | Region passed to `Ltr::Deploy::SagemakerDeployer`. The shipped file sets `us-east-1`. |

## search_time_features

A list of score names logged on the UBI query and sent again at query time.
Missing means `[]`.

`rank` and `relative_score` add columns named `<feature>_rank` and `<feature>_relative_score`.
Those columns are part of the model.
They are not listed here.
See [Features](features.md).

The shipped file sets `relevancy`, `bm25_name`, and `bm25_description`.

## optimized_features

The exact feature list that `ltr:optimize` chose.
Missing means the model uses the search-time features, the derived columns and the feature-store features.
When it is set, `all_features` returns this list as is.
Training and deployment read `all_features`, so they use only these names.
A derived feature that selection dropped stays dropped.
`ltr:optimize` writes it to the config file, and adds the key at the end of the file when it is missing.
It is the same list that `ltr:optimize` saves to SSM as `all_features`.
An empty list counts as missing.
When `ssm.enabled` is off, the loader logs a warning when this list differs from `search_time_features` plus `feature_store.features`.
Re-run `ltr:optimize` after you edit those lists.

## feature_engineering

A list of methods.
Missing or `[]` adds no columns.
An unknown name raises `ArgumentError` at load.

| Value | What it adds |
|---|---|
| `rank` | `<feature>_rank` inside each query. |
| `relative_score` | `<feature>_relative_score` inside each query. |

The methods run on `relevancy` and on names that start with `bm25_`.
`bm25_fields_matched` is skipped.
See [Features](features.md).

The shipped file sets both methods.

## feature_store

Per-document columns computed before query time.
See [Features](features.md).

| Key | Type | Missing | What it does |
|---|---|---|---|
| `feature_store.features` | list of strings | `[]` | Columns written into the feature store. `[]` is what the getter returns when the key is missing. Deploy only reads the key when `include_in_deployment` is `true`. Then a missing key, `null`, `{}` or `""` raises. An empty list `[]` builds no feature store. With `ssm.enabled`, deploy still needs the YAML key, but builds the store from the SSM list. An empty SSM list builds none. |
| `feature_store.include_in_deployment` | boolean | treated as `false` | Only `true` makes `SagemakerDeployer` bundle the feature store with the model, and `LocalDeployer` save it in the model file. |

The shipped file sets `purchase_count`, `add_to_cart_count`, and `view_count`, with `include_in_deployment: true`.

## feature_transformations

Not in the shipped file.
Missing means the columns are left as stored.

The value is a hash.
Each key is a transform name.
Each value is a list of feature names.

| Key | What it does |
|---|---|
| `log1p` | `log(value + 1)` for each listed feature. A negative or non-numeric value is left as it is. |
| `sqrt` | Square root. A negative or non-numeric value is left as it is. |
| `z_score` | `(value - mean) / stddev` over the dataset. `NaN` values are left out of the mean and stddev and stay `NaN`. A column whose stddev is 0 makes each present value `0.0`. A `NaN` stays `NaN`. A column with no value other than `NaN` gets no step. |

The transforms run in key order, and a feature can be under more than one. A `z_score` mean and standard deviation are taken after the transforms before it.
`ltr:aggregate` saves what it applied. Deploy ships it, and inference repeats it on the request values. See [Features](features.md#feature-transforms).

Any other key raises `ArgumentError` when the dataset is finalized.
A name that is not in the model's feature list is skipped with a warning.

## evaluation

The validator requires `evaluation.metrics` to be a non-empty list when the section is present.
Metric names are `ndcg`, `map`, `mrr`, `precision`, or `recall`, plus an optional `@k`.
See [Metrics](metrics.md).

| Key | Type | Missing | What it does |
|---|---|---|---|
| `evaluation.metrics` | list of strings | The evaluator raises if the key is missing. | Metrics computed after training. The shipped file sets `map@10`, `mrr@10`, `ndcg`, `ndcg@5`, `ndcg@12`, `precision`, `precision@5`, and `recall@5`. |
| `evaluation.split` | string | `test` | Which split is scored. Must be `train`, `val`, or `test` when set. A missing split falls back to `test` the same way `training.early_stopping_split` does. |
| `evaluation.min_relevance_grade` | number | The percentile is used. If both this key and the percentile are missing, the evaluator raises `ArgumentError`. | A document counts as relevant for MAP, MRR, precision, and recall when its label is at least this number. When both this key and the percentile are set, this key wins. NDCG does not use it. |
| `evaluation.min_relevance_percentile` | number | The evaluator raises if the grade is also missing. | Turned into a label threshold on the scored split. When set, it must be greater than 0 and less than 100. The shipped file sets `60`. |

`model.hyperparameters.eval_metric`, for example `ndcg@12`, is XGBoost's own metric for early stopping. XGBoost computes it. It does not use the code in `evaluation`, so its value can differ slightly from the gem's NDCG.

## optimization

Feature selection and the hyperparameter search. [Optimization](optimization.md) explains how they run.
When the section is present, the validator checks `optimization.split`, `optimization.feature_selection.strategy`, and `optimization.n_init`.
It also checks `optimization.metric_to_optimize`, `optimization.hyperparameter_search_space`, `optimization.iterations`, and the `optimization.bayesian_optimizer` options, so a bad value raises `Ltr::ConfigurationError` at load and not hours into a run.

| Key | Type | Missing | What it does |
|---|---|---|---|
| `optimization.split` | string | `val` | Split the search scores. Must be `train`, `val`, or `test` when set. Same fallback as `evaluation.split`. |
| `optimization.metric_to_optimize` | string | The hyperparameter search raises. | Metric to maximize. One of `ndcg`, `map`, `mrr`, `precision`, `recall`, with an optional `@` and a cutoff of at least 1. It does not have to be listed in `evaluation.metrics`. The shipped file sets `ndcg@12`. |
| `optimization.complexity_penalty` | number | `0` | Subtracted as features are added, so a smaller set can win. The shipped file sets `0.0001`. |
| `optimization.min_features` | integer | `1` | The search stops shrinking at this many features. The shipped file sets `4`. |
| `optimization.feature_selection.strategy` | string | `greedy_backward` | One of `greedy_backward`, `importance_ranked`, `rfe`. Anything else raises `Ltr::ConfigurationError`. With `validate: true` it raises at load. With `validate: false` it raises in `OptimizeFeatures#select_features`, before any training. |
| `optimization.search_time_features` | list of strings | `[]` | Candidate search-time features. This list is separate from the top-level `search_time_features`. |
| `optimization.feature_store_features` | list of strings | `[]` | Candidate feature-store features. Separate from `feature_store.features`. |
| `optimization.iterations` | integer | `50` | Steps in the hyperparameter search. An integer of at least 0. |
| `optimization.n_init` | integer | `5` | Random points before the search starts using the model. An integer of at least 1. |

`optimization.hyperparameter_search_space` is a hash.
Each key is a hyperparameter name.
Each value is a hash with a numeric `min` and `max`, and `min` must be at most `max`.
The search samples those ranges and merges the sample onto `model.hyperparameters`.
The key is required when the hyperparameter search runs.
An empty hash raises.

The shipped file searches `colsample_bytree`, `learning_rate`, `max_depth`, `min_child_weight`, and `subsample`.

### optimization.bayesian_optimizer

A hash of extra optimizer settings.
Missing means the defaults in `lib/ltr/optimize/bayesian_optimizer.rb`.

`iterations` and `n_init` come only from `optimization.iterations` and `optimization.n_init`. `seed` comes from the top-level `seed`.
Any key that is not in the table logs an unknown-key warning and is ignored.

| Key | Missing | What it does |
|---|---|---|
| `candidates_per_iteration` | `1000` | Points scored each step while picking the next sample. An integer of at least 1. The shipped file sets `1000`. |
| `noise_variance` | `0.1` | Noise assumed on each observed score, after the scores are standardized to mean 0 and std 1. The shipped file sets `0.1`. |
| `kernel_lengthscale` | `0.3` | RBF length scale. The default refit replaces it at the first guided step. It is used as-is when `optimize_hyperparameters_every` is `0`. A number above 0. The shipped file sets `0.3`. |
| `kernel_variance` | `1.0` | RBF variance. The default refit replaces it at the first guided step. It is used as-is when `optimize_hyperparameters_every` is `0`. A number above 0. The shipped file sets `1.0`. |
| `ei_xi` | `0.5` | Exploration term, in units of the score std. It falls in a straight line to `ei_xi / iterations` on the last step. The shipped file sets `0.5`. |
| `early_stopping_patience` | `10` | Stop after this many steps in a row with expected improvement under the threshold. An integer of at least 1. The run also stops when every candidate sampled for a step was already evaluated. |
| `early_stopping_threshold` | `0.0001` | A step counts as flat when expected improvement is below this fraction of the score range seen so far. A number of at least 0. |
| `local_refinement_fraction` | `0.2` | Share of `candidates_per_iteration` spent near the random candidates with the highest expected improvement in the same batch. At least 0 and below 1. |
| `local_refinement_top_k` | `5` | How many of those random candidates get that local search. An integer of at least 1. |
| `local_refinement_radius_start` | `0.2` | Starting size of the local nudge, in unit space. A number of at least 0. |
| `local_refinement_radius_end` | `0.02` | Ending size of the local nudge. A number of at least 0. |
| `optimize_hyperparameters_every` | `10` | Re-fit the kernel every this many steps. An integer of at least 0. `0` turns that off. |

## ubi_data_loader

OpenSearch source for query and event documents.
See [UBI documents](ubi-documents.md).

| Key | Type | Missing | What it does |
|---|---|---|---|
| `ubi_data_loader.n_events` | integer | The loader raises. | How many events to pull. Only events of cascade actions count. Must be a positive number. The shipped file sets `10000`. See [UBI documents](ubi-documents.md#which-documents-the-pipeline-reads). |
| `ubi_data_loader.max_days_ago` | integer | The loader raises. | Number of whole UTC days the window reaches back from the current UTC date. The window runs from `00:00:00Z` on the first day to `23:59:59Z` on the current UTC date. The host time zone does not change either bound. The shipped file sets `30`. |
| `ubi_data_loader.batch_size` | integer | `100` on the ruby engine. `10000` on the sqlite engine. | Page size for the OpenSearch scroll. The shipped file sets `10000`. |
| `ubi_data_loader.opensearch.url` | string | The loader raises `ArgumentError`. | OpenSearch URL. The shipped file reads `ENV["OPENSEARCH_URL"]`. |
| `ubi_data_loader.opensearch.username` | string | passed as `nil` | Passed to `Ltr.config.opensearch_connect_options`. The shipped file reads `ENV["OPENSEARCH_USERNAME"]`. |
| `ubi_data_loader.opensearch.password` | string | passed as `nil` | Same, from `ENV["OPENSEARCH_PASSWORD"]`. |
| `ubi_data_loader.index.queries` | string | the search fails | Query index name. The shipped file sets `ubi_queries`. |
| `ubi_data_loader.index.events` | string | the search fails | Event index name. The shipped file sets `ubi_events`. |
| `ubi_data_loader.custom_filters` | string | no extra filters | Path to a YAML file. `YAML.load_file` reads it. The file has two keys, `queries` and `events`. Each value is a list of OpenSearch filter clauses. Those clauses are added to the bool filter. A value that is not a list raises `ArgumentError`. |

## dataset_builder

| Key | Type | Missing | What it does |
|---|---|---|---|
| `dataset_builder.aggregation_engine` | string | `ruby` | `ruby` or `sqlite`. Anything else fails at load. |
| `dataset_builder.split_ratios` | hash | `train: 0.7`, `val: 0.15`, `test: 0.15` | Shares of queries assigned to each split. The keys must be exactly `train`, `val`, and `test`. Each value is from 0 to 1. They must sum to 1. `train` must be greater than 0. |
| `dataset_builder.query_id_field` | string | `query_id` | Field that joins a query document to its events. |
| `dataset_builder.doc_id_field` | string | `doc_id` | Field on the event that names the document. |
| `dataset_builder.hit_ids_field` | string | `query_response_hit_ids` | Query field whose order is the order the page showed. Position is the index in that list plus 1. A scored document missing from the list is not a row. A query without the field is skipped with a warning. The run raises only when no query has it. |
| `dataset_builder.additional_qid_fields` | list of strings | `[]` | Extra fields appended to the query grouping key, after `user_query`. Both engines add them to the query `_source`. The values are compared as text, so `1` and `"1"` are one value. Each name must match `[a-z_][a-z0-9_]*`, must not be reserved (such as `qid`, `rn` or `positives`), must not be listed twice, and must not equal an `<action>_count` column. A bad name raises `Ltr::ConfigurationError` before the download. See [aggregation-engines.md](aggregation-engines.md). |
| `dataset_builder.should_shuffle_data` | boolean | shuffle stays on | Only `false` keeps query order. Any other value shuffles before the split. The shuffle uses the top-level `seed`. |
| `dataset_builder.min_documents_per_query` | integer | `3` | Queries with fewer documents are dropped. When set, it must be a positive integer. |
| `dataset_builder.label_quantiles` | integer | `10` | Bucket count for `QuantileLabelTransformer` only. Other transformers ignore it. When set, it must be an integer of at least 3. With `validate: true` it raises `Ltr::ConfigurationError` at load. With `validate: false` it raises when `QuantileLabelTransformer` runs. |
| `dataset_builder.cascade_cutoff` | boolean | cutoff stays on | Only `false` turns it off. When set, it must be `true` or `false`. On, rows below the deepest action in the session are dropped. Off, those rows stay, and a document never examined in any session is a label of 0. |
| `dataset_builder.negative_downsample_ratio` | number | keep every negative | Only read when `cascade_cutoff` is `false`. Must be a positive number. Each query keeps at most `ceil(ratio × positives)` negatives, the ones with the lowest hash rank from the top-level `seed`. Setting it while the cutoff is on fails at load. |
| `dataset_builder.debug_mode` | boolean | off | Only `true` turns it on. When set, it must be `true` or `false`. On, `BehaviouralFeatureBuilder` does not run. Each `*_count` column stays at the per-query grain, `impression_count` is kept, and `conversion_features` are absent. Do not train on that file. Training warns about each missing feature, drops it, and trains on the rest. It raises `ArgumentError` only when no feature is left. |

### dataset_builder.conversion_rate_targets

How `raw_label` is built.
Each entry is one rate.
The label is the weighted sum of those rates.
See [Labels from behavior](labels-from-behavior.md).

Aggregation needs the key. A missing or empty list raises `Ltr::ConfigurationError` when `ltr:aggregate` starts, before any OpenSearch call.
A config used only to log events, train or deploy does not need it.
When the key is present it must be a non-empty list of hashes.

| Key | Required | What it does |
|---|---|---|
| `name` | yes | Name used in errors and logs. |
| `numerator` | yes | Count column for the top of the rate. |
| `denominator` | no | Count column for the bottom of the rate. Missing means `impression_count`. Must be a string when set. |
| `weight` | yes | Multiplies the rate. A number, 0 or greater. |
| `nu` | yes | Smoothing strength. A number greater than 0. |
| `allow_invariant_violation` | no | `true` or `false`. A numerator above its denominator raises unless this is `true`. Then the row is logged and kept. |

The shipped file sets `ctr` (weight 1, nu 50), `atcr` (weight 2, nu 100), and `cvr` (weight 3, nu 150).
None of them set `denominator` or `allow_invariant_violation`.

### dataset_builder.conversion_features

Ratios written as feature-store columns.
Missing means none.

Each entry is a hash with `name`, `numerator`, and `denominator`.
The value is `numerator / denominator` after counts are summed across the train-split queries for that document. A document with no train rows gets no ratio value in the dataset. The feature store uses the ratio from the val and test totals when the denominator is above 0.
Each `numerator` and `denominator` must be `impression` or a cascade action. Any other action raises `Ltr::ConfigurationError` when `ltr:aggregate` starts, before any OpenSearch call, because the loader does not build a count column for it. A config used only to train or deploy is not checked.
A missing column logs a warning and skips that feature.
A `name` of `split`, `label`, or the configured `query_id_field` or `doc_id_field` raises `Ltr::ConfigurationError`.
These columns are not written when `debug_mode` is `true`.

The shipped file sets `cart_conversion` (`add_to_cart_count / view_count`) and `purchase_conversion` (`purchase_count / view_count`).

## dataset_aggregation

Used by the sqlite engine.
The ruby engine does not read it.

| Key | Type | Missing | What it does |
|---|---|---|---|
| `dataset_aggregation.staging_root` | string | the system temp directory | Directory for the scratch SQLite file. A relative path is joined to `Ltr.config.root`. An absolute path is used as given. A blank value, which is what the shipped file has, uses the temp directory. |
| `dataset_aggregation.sqlite.cache_size_mb` | integer | `256` | SQLite cache size in megabytes. When set, it must be a positive integer. |
| `dataset_aggregation.sqlite.page_size` | integer | `8192` | SQLite page size. When set, it must be a positive integer, a power of two, from 512 to 65536. |

The section itself must be a hash when present.

## dataset_enricher

| Key | Type | Missing | What it does |
|---|---|---|---|
| `dataset_enricher.class` | string | no enricher runs | Class name resolved with `constantize` when the dataset pipeline runs. A name that does not resolve raises `Ltr::ConfigurationError` before any download. The class implements `Ltr::DatasetAggregation::DatasetEnricher#fetch_features` and returns its frame keyed by `dataset_builder.doc_id_field`. The shipped file leaves it commented out. |

## label_transformer

Turns `raw_label` into `label` before training.
A blank `class` uses `Ltr::DatasetAggregation::IdentityLabelTransformer`.
The shipped file sets `Ltr::DatasetAggregation::SqrtLabelTransformer`.

A class that does not resolve raises `Ltr::ConfigurationError` when `ltr:aggregate` starts, before any download. It is not checked at config load.
Settings on the two per-query classes are checked at load.

| `class` | What it writes |
|---|---|
| `Ltr::DatasetAggregation::SqrtLabelTransformer` | `sqrt(raw_label)`. A negative value is left as it is. Shipped default. |
| `Ltr::DatasetAggregation::IdentityLabelTransformer` | `raw_label` unchanged. Also the fallback when `class` is blank. |
| `Ltr::DatasetAggregation::LogPlusOneLabelTransformer` | `log(1 + raw_label)`. A negative value is left as it is. |
| `Ltr::DatasetAggregation::QuantileLabelTransformer` | Quantile buckets. The bucket count is `dataset_builder.label_quantiles`. |
| `Ltr::DatasetAggregation::PerQueryKMeansLabelTransformer` | Bins each query on its own. |
| `Ltr::DatasetAggregation::PerQueryMinMaxLabelTransformer` | Rescales each query on its own. |
| Your class | Extend `Ltr::DatasetAggregation::LabelTransformer`. Read `:raw_label`. Write `:label`. |

Per-query settings.
Other classes ignore them.
A bad value fails at load.

| Key | Class | Missing | Rule |
|---|---|---|---|
| `label_transformer.groups` | k-means | `5` | Integer of at least 2. Labels run from `offset` to at most `offset + groups - 1`. |
| `label_transformer.offset` | k-means | `0` | Integer of 0 or more. Added to every label. |
| `label_transformer.range` | min-max | `[0, 1]` | `[low, high]` with `0 <= low < high`. |

[Label transformers](label-transformers.md) explains what each class writes, how the per-query settings change NDCG, and how to write your own class.

## deploy

`deploy.local` and `deploy.enabled` are separate switches.

Both deploys compare the `deploy.metric` score to `deploy.minimum_metric_value`. A deploy runs when the score is at or above the minimum.

`deploy.local: true` writes the booster to `deploy.local_path` after training, whatever `deploy.enabled` is.
Below the minimum, it writes no file and `result[:local_deployment]` has `reason: :below_threshold`.
A relative path is joined to `Ltr.config.root`.
If `deploy.local_path` is a symlink, the saved file replaces the symlink. Its target is not changed.
`deploy.local_path` is required when `deploy.local` is `true`.

`deploy.enabled: true` calls `Ltr::Deploy::SagemakerDeployer`.
Training requires `deploy.enabled` to be exactly `true` or `false`.
A missing `deploy` section fails at train time with `deploy.enabled must be true or false`.

| Key | Type | Missing | What it does |
|---|---|---|---|
| `deploy.enabled` | boolean | Train fails. | Gates the SageMaker deploy. The shipped file sets `false`. |
| `deploy.local` | boolean | local save is skipped | Gates the local file save. The save also needs the score to meet `deploy.minimum_metric_value`. The shipped file sets `false`. |
| `deploy.local_path` | string | required when `deploy.local` is `true` | File the booster is written to. The shipped file sets `tmp/ltr/models/ltr_model.ubj`. |
| `deploy.sagemaker_bucket` | string | SageMaker deploy and feature-store deploy raise. | S3 bucket. The shipped file reads `SAGEMAKER_BUCKET` and has no default. It must be set, for example to `my-ltr-bucket`. |
| `deploy.execution_role` | string | required when `deploy.enabled` is `true` | IAM role for the endpoint. The shipped `example_config.yml` fills it from `SAGEMAKER_EXECUTION_ROLE` through ERB. A host config without that line gets no fallback. |
| `deploy.instance_type` | string | `ml.m5.large` | SageMaker instance type. |
| `deploy.instance_count` | integer | `1` | SageMaker instance count. |
| `deploy.image_uri` | string | The AWS `sagemaker-xgboost:3.0-5` image for `training.s3_region`, from the account in `Ltr::Deploy::SagemakerEndpoint::IMAGE_REGISTRY_ACCOUNTS`. A region not in that list raises `Unsupported region` without this key. An empty string counts as unset. | Inference image the endpoint runs. It must be an ECR image on the host `<account>.dkr.ecr.<region>.amazonaws.com` for the endpoint's region. Any other value raises before the upload. Use a `sagemaker-xgboost` image from the [AWS XGBoost container page](https://docs.aws.amazon.com/sagemaker/latest/dg/xgboost.html). The registry account differs by region. `code/inference.py` needs the XGBoost container. It does not run on a PyTorch image. |
| `deploy.metric` | string | required when `deploy.enabled` or `deploy.local` is `true` | Metric that gates both deploys. It must be one of `evaluation.metrics` when that list is non-empty. It must also be a key the evaluator returned. The shipped file sets `ndcg`. |
| `deploy.minimum_metric_value` | number | required when `deploy.enabled` or `deploy.local` is `true` | Each deploy runs when the metric is greater than or equal to this number. The shipped file sets `0.5`. |

## inference

| Key | Type | Missing | What it does |
|---|---|---|---|
| `inference.sagemaker.open_timeout` | number | `0.5` | HTTP open timeout, in seconds, for `Ltr::Inference::SagemakerClient`. |
| `inference.sagemaker.read_timeout` | number | `0.5` | HTTP read timeout, in seconds, for the same client. |

The shipped file sets both to `0.5`.
Other keys under `inference` are not read.

## ssm

When `ssm.enabled` is `true`, training reads the feature list and the hyperparameters from SSM Parameter Store.
It does not use the lists in the YAML.
Optimize writes those parameters when it is enabled.
`ltr:optimize` also reads them. It replaces `model.hyperparameters` with the SSM values before it searches, and falls back to the YAML values only when the parameter does not exist yet.

The validator requires the three paths when `enabled` is `true`.

| Key | Type | Missing | What it does |
|---|---|---|---|
| `ssm.enabled` | boolean | treated as `false` | Turns SSM reads and writes on. Only the boolean `true` turns them on. The string `"true"` does not. The shipped file sets `false`. |
| `ssm.all_features_param_path` | string | required when enabled | Parameter that stores the full feature list. The shipped file sets `/ltr/optimization/all_features`. |
| `ssm.feature_store_features_param_path` | string | required when enabled | Parameter that stores the feature-store feature list. The shipped file sets `/ltr/optimization/feature_store_features`. |
| `ssm.hyperparameters_param_path` | string | required when enabled | Parameter that stores the hyperparameter hash. The shipped file sets `/ltr/optimization/hyperparameters`. |
