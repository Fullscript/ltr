# `lib/ltr/train`

The training pipeline for the `ltr` gem: it trains an XGBoost learning-to-rank model from the modelling dataset, evaluates it against the configured ranking metrics, and deploys it when eligible. Everything here lives in the `Ltr::Train::` namespace and is orchestrated by `ModellingPipeline.call(config)`.

The dataset carries three splits. Which split each stage reads is set in config. The [Data splits](../../../docs/data-splits.md) guide explains how queries are split and which split each stage reads.

## Files

| File | Purpose |
|---|---|
| `modelling_pipeline.rb` | `ModellingPipeline.call(config)` entry point that loads the dataset, trains and evaluates the model, and deploys it to SageMaker (and/or locally) when above the configured threshold. |
| `deploy_metric.rb` | Reads `deploy.metric`, `deploy.minimum_metric_value` and the score for both deploys. Raises when one is missing or not numeric. |
| `deploy_gate.rb` | Checks `deploy.enabled`, the deploy metric and `deploy.minimum_metric_value`, deploys to SageMaker when the score passes. |
| `optimization_split_report.rb` | Evaluates the booster on the optimization split too and logs the gap to the reported split. |
| `xgb_trainer.rb` | Trains an XGBoost learning-to-rank model, sourcing features and hyperparameters from SSM when enabled and otherwise from the config. When `early_stopping_rounds` is set and the best round is before the last round, it trains a second time for `best_iteration + 1` rounds with early stopping off. |
| `xgb_evaluator.rb` | Evaluates a trained booster on the configured evaluation split, computing the configured ranking metrics per query group. |
| `eval_logger.rb` | XGBoost callback that logs the per-round eval lines (`verbose_eval`) to `Ltr.config.logger`, not to stdout. |
| `evaluation_cache.rb` | Caches one sorted split so repeated feature/hyperparameter trials skip re-sorting rows and rebuilding prediction inputs. |
| `utils.rb` | Shared training helpers, chiefly filtering requested features down to the columns actually present in the dataset. |
