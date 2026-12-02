# `lib/ltr/deploy`

Deployment of trained models within the `Ltr::Deploy` namespace: packaging the XGBoost booster with Python inference artifacts, pushing to a SageMaker endpoint, building the feature store for the model archive, and persisting a model locally. This is the bridge between the training pipeline's output and query-time inference. Both model deployers read the [`.serving.json` file](../../../docs/model-files.md#dataset-serving-file) next to the dataset before saving the model.

## Subfolders

| Folder | Purpose |
|---|---|
| `artifacts/` | Python inference artifacts (`code/inference.py`, `code/requirements.txt`) packaged into the SageMaker model tarball; ignored by the Zeitwerk autoloader since it contains no Ruby. `inference.py` runs in the SageMaker XGBoost container. Its `transform_fn` answers bad input with HTTP 400 for a `BadRequestError`. It clamps an infinite or too large number to the float32 range instead; see [inference](../../../docs/inference.md). |

## Files

| File | Purpose |
|---|---|
| `feature_extractor.rb` | Extracts the configured per-document feature values from the modelling dataset CSV, taking the first occurrence of each document. |
| `feature_store_deployer.rb` | Builds the feature store map from the modelling dataset. It also fills missing values from `fallback_feature_totals` in the serving file. It is for `SagemakerDeployer` and `LocalDeployer` to bundle with the model. Reports failures through `Ltr.config.report_error` and re-raises. |
| `local_deployer.rb` | Persists a trained booster to the configured `deploy.local_path` when local deployment is enabled and the deploy metric meets the minimum, with the feature transform steps, the one-hot column names and the feature store stored in the model file. |
| `sagemaker_deployer.rb` | Runs the deploy in order: builds `ModelPackager` with a feature list lambda that `ModelPackager` resolves after it saves the model, then builds `SagemakerEndpoint`. |
| `model_packager.rb` | Packages the booster with the Python inference code into a `model.tar.gz` built in a temp folder, and uploads the tarball to S3. |
| `sagemaker_endpoint.rb` | Creates/updates the SageMaker model, endpoint config, and endpoint, and waits for it to be `InService` on the new endpoint config. |
| `ssm_feature_source.rb` | Reads an optimized feature list from SSM for `SagemakerDeployer` and `FeatureStoreDeployer`. |
