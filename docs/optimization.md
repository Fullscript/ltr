# Optimization

`ltr:optimize` runs `Ltr::Optimize::OptimizePipeline`, which picks the features and the XGBoost hyperparameters that `ltr:train` uses. This page explains what one trial is, the order of feature selection and the hyperparameter search, how the Bayesian search picks each hyperparameter point to try, and which config sections and AWS Systems Manager Parameter Store (SSM) parameters the pipeline writes.

## What a trial is

A trial trains one XGBoost model on the `train` split, with early stopping on `training.early_stopping_split`. It then scores `optimization.metric_to_optimize` on `optimization.split`, averaged over the queries in that split. Both stages of the pipeline are a series of trials. The shipped config early stops on `test` and scores `ndcg@12` on `val`. [Data splits](data-splits.md#which-split-each-stage-reads) explains the split roles and the fallback to `test` when a split has no rows.

## The order of the two stages

| Stage | Changes per trial | Fixed |
|---|---|---|
| 1. Feature selection, `OptimizeFeatures` | the feature set | `model.hyperparameters` |
| 2. Hyperparameter search, `OptimizeHyperparameters` | the `hyperparameter_search_space` values | the stage 1 features |

The pipeline runs each stage once, in this order, so stage 1 trains with the hyperparameters already in the config. When `ssm.enabled` is `true`, the hyperparameters in SSM replace `model.hyperparameters` before stage 1 starts. The YAML values are used only when the SSM parameter does not exist yet.

## Feature selection

The candidate features are `optimization.search_time_features`, the features that `feature_engineering` derives from them (such as `bm25_name_rank`), and `optimization.feature_store_features`. A candidate that is not a column in the dataset is left out with a warning. For a text column from a `dataset_enricher`, list its `<column>_<value>` flag names. The source column is not in the dataset. The top-level `search_time_features` and `feature_store.features` are not candidates. They are what the pipeline writes at the end.

The strategy in `optimization.feature_selection.strategy` tries smaller sets, never below `optimization.min_features` features. It keeps the set with the highest penalized score, `raw_score - feature_count * complexity_penalty`. With the shipped `complexity_penalty: 0.0001`, each kept feature lowers the penalized score by 0.0001 `ndcg@12`. Set it below the metric gain one useful feature brings. A larger value pushes the set down to `min_features`. [Feature selection](feature-selection.md) shows how to pick it and compares the three strategies and their cost in trainings. Every optimize trial is seeded, so a different top-level `seed` can choose a different feature list.

## The search space

Each key in `optimization.hyperparameter_search_space` has a `min` and a `max`, and `SearchSpace` gives each parameter one of two types and one of two scales:

- A parameter is an integer when both bounds are integers, like `max_depth: {min: 3, max: 10}`. Otherwise it is a float.
- A parameter uses a log scale when both bounds are positive and `max / min` is at least 20. Otherwise the scale is linear. None of the five shipped parameters has a ratio that large.

The search works on a unit cube. Each parameter maps to a number from 0 to 1, on its own scale, and integer parameters are rounded and kept inside their bounds when a unit-cube point turns back into parameter values. The Gaussian process measures distance between points in this cube, so every parameter has the same weight whatever its units.

## The hyperparameter search

`BayesianOptimizer` minimizes, so each trial returns the negative of the metric. A hyperparameter trial merges the sampled values over the full `model.hyperparameters` hash, then trains and scores as above.

```mermaid
flowchart TB
    A["5 Latin hypercube points<br>one trial each"] --> B["Fit the Gaussian process<br>to every trial so far"]
    B --> C["Score 1,000 candidates<br>by expected improvement"]
    C --> D["Run a trial on the candidate<br>with the highest score"]
    D --> E{{"50 guided trials, or 10 in a row<br>with tiny expected improvement?"}}
    E -->|"no"| B
    E -->|"yes"| F["Keep the trial<br>with the best metric"]
```

**Starting points.** `optimization.n_init: 5` trials come from a Latin hypercube. Each parameter's 0 to 1 range is cut into 5 equal slices, and each slice gives one value at a random place inside it. The slices are shuffled separately for each parameter, so each trial gets a different mix.

**The Gaussian process.** `GaussianProcess` fits an RBF kernel to the unit-cube points and their trial values. Before guided trials 1, 11, 21, 31 and 41, it tries 24 pairs of length scale and variance and keeps the pair with the highest log marginal likelihood. `optimization.bayesian_optimizer.optimize_hyperparameters_every` sets that interval. It defaults to 10. `kernel_lengthscale: 0.3` and `kernel_variance: 1.0` are used as-is only when the interval is `0`. When the interval is positive, the first guided trial refits the kernel first, so the default refit replaces them.

**Expected improvement.** `ExpectedImprovement` scores a point by how far its predicted value is expected to fall below a target. The target is the best trial value so far minus a margin `xi`. `xi` is in units of the score std. It starts at `optimization.bayesian_optimizer.ei_xi: 0.5` and falls in a straight line to `ei_xi / iterations` on the last step, which is 0.01 with 50 trials.

**Candidates.** `CandidateSelector` scores `optimization.bayesian_optimizer.candidates_per_iteration: 1000` points on each guided trial. 800 are random points in the space. The other 200 are random changes to the 5 random points with the highest expected improvement in that same batch. Each change moves every unit-cube value by up to a radius, and the radius falls from 0.2 on the first guided trial to 0.02 on the last. The candidate with the highest expected improvement is the next trial. The top-level `seed` seeds the starting points and the candidates. Each trial trains XGBoost with the same top-level `seed`.

**Stopping.** The search stops after `optimization.iterations: 50` guided trials, so a full search is 55 trainings. It stops early after 10 guided trials in a row where the highest expected improvement is below 0.0001 times the range of trial values seen so far.

The result is the best trial that actually ran, not a point that the Gaussian process predicts. Its values are merged over `model.hyperparameters`. [Config](config.md#optimization) lists every key in this section and its default.

## What gets written back

`UpdateConfig` rewrites four sections of the override config file, or of the base file when there is no override:

| Section | New value |
|---|---|
| `search_time_features` | the kept search-time features and the kept derived features |
| `feature_store.features` | the kept feature-store features |
| `optimized_features` | the full kept feature list, the same list that is saved to SSM as `all_features` |
| `model.hyperparameters` | the full hash, including the keys that were not searched |

It rewrites the lines under each key and keeps the comments. It adds a section that is missing. [Config](config.md#change-the-config-from-ruby) lists its matching rules and where it adds a section.

When `ssm.enabled` is `true`, `Ssm::Saver` then writes three JSON values to the paths in the `ssm` section. These are the full kept feature list, the kept feature-store features and the hyperparameters. The kept feature-store list may be empty. Each write replaces the old value. With SSM enabled, `ltr:train` reads these parameters and ignores the YAML features and `model.hyperparameters`. See [Config](config.md#ssm).
