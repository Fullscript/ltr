# `lib/ltr/optimize`

This directory selects model features and tunes XGBoost hyperparameters. It reads the modelling dataset and config. When `ssm.enabled` is `true`, it uses saved SSM hyperparameters only for keys in `optimization.hyperparameter_search_space`. It writes the selected values to the config file and, when enabled, SSM. Call `Ltr::Optimize::OptimizePipeline.call(config)` or run `ltr:optimize`. The classes live in the `Ltr::Optimize::` namespace. [Optimization](../../../docs/optimization.md) explains the search.

## Subfolders

| Folder | Purpose |
|---|---|
| `feature_selection/` | The interchangeable search strategies, selected by `optimization.feature_selection.strategy`: `greedy_backward` (default), `rfe` and `importance_ranked`. |

## Files

| File | Purpose |
|---|---|
| `optimize_pipeline.rb` | `OptimizePipeline.call(config)` entry point that loads the dataset, runs feature and hyperparameter optimization, then writes the results back to the config file and SSM. |
| `optimize_features.rb` | Runs the configured `feature_selection/` strategy over the optimization features, owning the feature list and the shared evaluation cache. |
| `optimization_dataset.rb` | Holds the dataset and the resolved early stopping and optimization splits for one run. |
| `optimize_hyperparameters.rb` | Tunes XGBoost hyperparameters via `BayesianOptimizer` over the configured search space, scoring candidates on the optimization split. |
| `base_hyperparameters.rb` | Prepares hyperparameters for optimization and training, omitting unset values. |
| `bayesian_optimizer.rb` | Gaussian-process-based Bayesian optimization over a bounded search space using expected improvement, with early stopping and local refinement. |
| `candidate_selector.rb` | Draws global and local candidates for one iteration, scores them with `ExpectedImprovement` and returns the best one that was not evaluated yet, or `nil` when all were. |
| `expected_improvement.rb` | The expected improvement score and the normal pdf/cdf it uses. |
| `gaussian_process.rb` | Gaussian process regression with an RBF kernel used as the surrogate model, including kernel hyperparameter selection via log marginal likelihood. |
| `cholesky_decomposition.rb` | Pure linear-algebra utilities for Cholesky decomposition and forward/back substitution used by the Gaussian process. |
| `search_space.rb` | Bounded hyperparameter search space supporting random sampling, Latin hypercube sampling, and unit-cube normalization for int/float parameters. |
| `update_config.rb` | Writes selected features and hyperparameters to the YAML config file. Keeps comments that sit on their own lines and adds missing sections. An inline comment on a replaced feature or hyperparameter is lost. |
