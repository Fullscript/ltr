# Run the pipelines from a host app

This page lists the AWS resources the gem uses, how to call each pipeline from Ruby, and what the deployment results hold. For the host settings and environment variables, see [Host integration](host-integration.md).

## AWS resources

- **S3**: dataset read and write, [dataset serving files](model-files.md#dataset-serving-file), model tarballs, and feature store JSON (client from `Ltr.config.s3_client`)
- **SSM Parameter Store**: optimized features and hyperparameters (paths under `ssm.*_param_path`). The saver uses the `Intelligent-Tiering` tier, so a value over 4096 characters becomes an Advanced parameter. Advanced is billed per parameter per month, and SSM cannot move it back to Standard.
- **SageMaker**: model and endpoint deployment, and runtime invocation
- **OpenSearch**: the UBI `queries` and `events` indices

S3, SSM and SageMaker Runtime use the AWS SDK default credential and region chain. The deployer reads its region from `training.s3_region` instead. It has a built-in container image for each region in `Ltr::Deploy::SagemakerEndpoint::IMAGE_REGISTRY_ACCOUNTS`. Any other region raises `Unsupported region` unless `deploy.image_uri` is set.

[Run the pipelines on AWS](run-on-aws.md#before-you-start) shows how to create each one.

## Run the pipelines from Ruby

Each pipeline is `Pipeline.call(config)`. It returns a `Ltr::PipelineResult`. Read an output with `result[:key]`. Use `result.to_h` for a mutable copy of the output hash. A failed pipeline raises.

| Pipeline | Keys |
|---|---|
| `DatasetPipeline` | `rows`, `columns`, `enriched`, `dataset_path` |
| `OptimizePipeline` | `features`, `hyperparameters`, `ssm_saved` |
| `ModellingPipeline` | `metrics`, `optimization_split_metrics`, `deployed`, `deployment`, `local_deployment` |

`result[:deployed]` is true when the deploy gate sent the model to SageMaker. `result[:deployment]` and `result[:local_deployment]` are hashes with `deployed:` and `reason:` keys. They hold the outcome of the SageMaker deploy and of the local save. A `:below_threshold` hash also has `metric:`, `score:` and `threshold:` keys.

### Deployment results

`result[:deployment]` comes from `Ltr::Train::DeployGate` (`lib/ltr/train/deploy_gate.rb`). Its `reason` is one of three values:

| `reason` | `deployed` | Other keys |
|---|---|---|
| `:disabled` | `false` | none. `deploy.enabled` is `false`. |
| `:below_threshold` | `false` | `metric`, `score`, `threshold` |
| `:threshold_met` | `true` | `endpoint`, the hash that `SagemakerDeployer` returns |

`endpoint` has the keys `endpoint_name`, `endpoint_arn`, `status`, `creation_time` and `last_modified_time` (`lib/ltr/deploy/sagemaker_endpoint.rb`).

`result[:local_deployment]` comes from `ModellingPipeline` (`lib/ltr/train/modelling_pipeline.rb`). Its `reason` is one of three values:

| `reason` | `deployed` | Other keys |
|---|---|---|
| `:not_configured` | `false` | none. `deploy.local` is not `true`. |
| `:below_threshold` | `false` | `metric`, `score`, `threshold`. The `deploy.metric` score is below `deploy.minimum_metric_value`, so no file is written. A file from an earlier run stays in place and keeps being served. With no earlier file, `Ltr::Inference::LocalReranker` raises an XGBoost error when it loads the missing path. Check `result[:local_deployment][:reason]` before you rerank. |
| `:local_saved` | `true` | `path`, the file the model was saved to |

These hashes may change in a minor release.
