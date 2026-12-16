# Optimization

This page explains how `ltr:optimize` chooses features and XGBoost hyperparameters for a model. It also explains how to set the hyperparameter search ranges and where the chosen values are saved.

## Glossary

| Term | Meaning |
|---|---|
| Data split | One of `train`, `val` and `test`. Every row for a `user_query` goes into the same split. |
| Derived search-time feature | A `_rank` or `_relative_score` column that compares a document's score with the other candidates for the same query. `feature_engineering` names the methods, `rank` and `relative_score`. The gem recomputes the columns at inference. |
| Feature | A named number that describes one candidate, such as `bm25_name` or `purchase_count`. For each candidate, the model reads one value for each feature it uses. |
| Feature-store feature | A value that describes the document for every query, such as `purchase_count`. `feature_store.features` lists them. Inference takes the value from the request fields, or from the feature store when the request has none. |
| Hyperparameter | A training setting that the model does not learn from the data, such as `max_depth` or `learning_rate`. The config keeps them under `model.hyperparameters`. `ltr:optimize` searches for better values. |
| Search-time feature | A score the search engine computes for each query and document, such as `bm25_name`. The host logs it in `query_attributes.scores` for training and sends it in the request fields at query time. `search_time_features` lists them. |
| SSM | AWS Systems Manager Parameter Store. When `ssm.enabled` is `true`, the optimize pipeline writes its chosen features and hyperparameters there, and the modelling pipeline reads them. |
| XGBoost | The gradient-boosted tree library that trains the model and scores the candidates. The gem uses its `rank:ndcg` objective. |

The full list is in the [glossary](glossary.md).

## What a trial is

A trial trains one model on `train` and scores it on a data split. The table shows which settings control the trial.

| Setting | Rule |
|---|---|
| `training.early_stopping_split` | The split used to stop training when the model stops improving. It defaults to `test`. |
| `optimization.split` | The split used to score the model. It defaults to `val`. |
| `optimization.metric_to_optimize` | The metric to maximize. It is required and the example config sets it to `ndcg@12`. |
| `seed` | The seed used for each model training and the hyperparameter search. It defaults to `1967`. |

The metric is averaged over the query groups in the scoring split. [Metrics](metrics.md) explains the available metrics. [Data splits](data-splits.md#which-split-each-stage-reads) explains the split roles and what happens when a split has no rows.

## Feature selection

Feature selection starts with `model.hyperparameters` and omits unset (`null`) values. When `ssm.enabled` is `true`, a saved SSM value replaces the config value only if its key is in `optimization.hyperparameter_search_space`. All other values come from the config. If the SSM parameter is missing, feature selection uses only config hyperparameters.

[Feature selection](feature-selection.md) explains how to list candidates and choose a strategy. The candidate lists are separate from `search_time_features` and `feature_store.features`, which receive the chosen features.

A feature set whose booster has non-finite position bias is skipped with a warning. A strategy that can only continue from that set stops and keeps the best valid set. The run fails if the booster on all candidate features is invalid.

## The search space

Set `optimization.hyperparameter_search_space` to a non-empty mapping of hyperparameter names to numeric `min` and `max` bounds. The key is required and each `min` must be at most `max`. The table shows how the gem interprets the bounds.

| Bounds | Search rule |
|---|---|
| Both bounds are integers | Try integer values within the bounds. |
| Either bound is not an integer | Try decimal values within the bounds. |
| Both bounds are positive and `max` is at least 20 times `min` | Use a logarithmic scale. |
| Any other bounds | Use a linear scale. |

## The hyperparameter search

The pipeline uses [Bayesian optimization](https://en.wikipedia.org/wiki/Bayesian_optimization) to choose hyperparameters for the selected features. Each trial uses the sampled values with the other training settings in `model.hyperparameters`.

The table shows how the search chooses trials.

| Stage | Rule |
|---|---|
| Initial trials | `optimization.n_init` defaults to `5` trials and must be an integer of at least `1`. The gem samples across each range and skips repeated combinations. |
| Guided trials | `optimization.iterations` defaults to `50` trials and must be an integer of at least `0`. The gem uses the scores of completed trials to predict how much each sampled combination could improve the result. It tries the untried combination with the highest expected improvement. |
| Result | The gem keeps the values from the trial with the highest metric score. |

The table shows when guided trials stop before the configured limit.

| Condition | Result |
|---|---|
| The predicted improvement is small for consecutive guided trials | `optimization.bayesian_optimizer.early_stopping_patience` defaults to `10` trials and must be an integer of at least `1`. `optimization.bayesian_optimizer.early_stopping_threshold` defaults to `0.0001` and must be at least `0`. The improvement is small when it is below the threshold times the range of scores seen so far. |
| Every sampled combination has already been tried | The search stops without another trial. |

A trial can be rejected when its booster has non-finite position bias. The search logs a warning and records the trial with no score. A rejected trial does not count toward the early stopping patience. The search fails if no trial has a score.

[Config](config.md#optimizationbayesian_optimizer) lists the other settings for the search and their defaults.

## What gets written back

The pipeline writes the chosen values to the override config file when there is one, or to the base config file otherwise. The table shows the sections it writes.

| Section | Value |
|---|---|
| `search_time_features` | The chosen search-time features and derived search-time features. |
| `feature_store.features` | The chosen feature-store features. |
| `optimized_features` | The full chosen feature list. |
| `model.hyperparameters` | The chosen values and the config values for keys outside the search space. Unset (`null`) values are omitted. |

When `ssm.enabled` is `true`, the pipeline also saves the full feature list, the feature-store feature list and the hyperparameter mapping as JSON in SSM. Each value replaces the old value at its configured path. Training uses saved hyperparameters only for keys in `optimization.hyperparameter_search_space`, so YAML edits to other keys take effect without an SSM update. [Config](config.md#ssm) lists the paths.
