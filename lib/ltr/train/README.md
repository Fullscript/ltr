# `lib/ltr/train`

This directory trains and evaluates an XGBoost ranking model. It reads the modelling dataset and config and deploys the model when enabled and the score meets the threshold. Call `Ltr::Train::ModellingPipeline.call(config)` to run it. The classes live in the `Ltr::Train::` namespace. The [Data splits](../../../docs/data-splits.md) guide explains which split each stage reads.

## Files

| File | Purpose |
|---|---|
| `modelling_pipeline.rb` | Loads the dataset and trains and evaluates a model. Deploys to enabled destinations when the score meets the configured threshold. |
| `deploy_metric.rb` | Reads `deploy.metric` and `deploy.minimum_metric_value` and compares the score with the threshold for both deploys. Raises when the minimum is not numeric or the metric is missing, unknown or has no score. |
| `deploy_gate.rb` | Checks `deploy.enabled` and deploys to SageMaker when the metric meets `deploy.minimum_metric_value`. |
| `optimization_split_report.rb` | Evaluates the booster on the optimization split too and logs the gap to the reported split. |
| `xgb_trainer.rb` | Trains an XGBoost ranking model and omits unset (`null`) hyperparameters. When `ssm.enabled` is `true`, it reads features from SSM and uses saved hyperparameters only for keys in `optimization.hyperparameter_search_space`. When `model.hyperparameters.early_stopping_rounds` is set and the best round is before the last, it trains again for `best_iteration + 1` rounds with early stopping off. |
| `xgb_evaluator.rb` | Evaluates a trained booster on the configured evaluation split, computing the configured ranking metrics per query group. |
| `eval_logger.rb` | XGBoost callback that logs the per-round eval lines (`verbose_eval`) to `Ltr.config.logger`, not to stdout. |
| `evaluation_cache.rb` | Caches a sorted split and prediction inputs for repeated model evaluations. |
| `utils.rb` | Filters requested features to the columns present in the dataset. |
