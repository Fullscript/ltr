# `lib/ltr/deploy`

This directory deploys trained models for inference. It reads a booster and the [`.serving.json` file](../../../docs/features.md#feature-transforms) and saves a local model or deploys a SageMaker endpoint. Callers use `Ltr::Deploy::LocalDeployer.call` or `Ltr::Deploy::SagemakerDeployer.call`. The classes live in the `Ltr::Deploy::` namespace.

## Subfolders

| Folder | Purpose |
|---|---|
| `artifacts/` | Python inference files packaged with the SageMaker model. `transform_fn` returns HTTP 400 for a `BadRequestError`. See [inference](../../../docs/inference.md). |

## Files

| File | Purpose |
|---|---|
| `feature_extractor.rb` | Extracts the configured per-document feature values from the modelling dataset CSV. Each document keeps its first row that has a usable value. |
| `feature_store_deployer.rb` | Builds the feature store map from the modelling dataset. It fills missing values from `fallback_feature_totals` in the serving file. `SagemakerDeployer` and `LocalDeployer` bundle the map with the model only when `feature_store.include_in_deployment` is `true` and the feature list is not empty. Reports failures through `Ltr.config.report_error` and re-raises. |
| `local_deployer.rb` | Saves a booster to `deploy.local_path` with transform steps and one-hot column names. It also writes the feature store map when `FeatureStoreDeployer` builds one. |
| `sagemaker_deployer.rb` | Packages the booster and creates or updates the SageMaker endpoint. |
| `model_packager.rb` | Packages the booster with the Python inference code into a `model.tar.gz` built in a temp folder, and uploads the tarball to S3. |
| `sagemaker_endpoint.rb` | Creates/updates the SageMaker model, endpoint config, and endpoint, and waits for it to be `InService` on the new endpoint config. |
| `ssm_feature_source.rb` | Reads an optimized feature list from SSM for `SagemakerDeployer` and `FeatureStoreDeployer`. |
