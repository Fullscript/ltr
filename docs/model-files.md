# Model and feature store files

The files that deployment writes: the model, `features.json` and the feature store JSON. The model file also holds the feature transform steps and the one-hot column names. A local model file holds the feature store too. The dataset they are built from is in [Modelling dataset CSV](dataset-csv.md).

## Model file

- Format: XGBoost UBJSON.
- Local deployment writes the file to `deploy.local_path` when the `deploy.metric` score is at or above `deploy.minimum_metric_value` (see [Config](config.md#deploy)). `.ubj` is the extension in the shipped config. A relative path is resolved against the root directory set in the gem configuration.
- The deployer writes to a temp file and renames it over `deploy.local_path`. If that path is a symlink, the symlink is replaced. Its target is not changed.
- SageMaker deployment packages the model as `xgboost-model.ubj` in a `model.tar.gz`. The archive also holds `code/inference.py`, `code/features.json`, and `code/feature_store.json` when the feature store is included. The deploy builds the archive in a temp folder, not in the gem's install folder.
- Both deployments store the feature transform steps from training in the model file, as the XGBoost attribute `feature_transforms`. See [Feature transforms](#feature-transforms).
- Both deployments also store the one-hot column names from the dataset, as the XGBoost attribute `one_hot_columns`. See [One-hot columns](#one-hot-columns).
- Local deployment also stores the feature store in the model file, as the XGBoost attribute `feature_store`, when `feature_store.include_in_deployment` is `true`. See [Feature store JSON](#feature-store-json). The SageMaker model does not carry it, because the store is bundled as a file.
- The archive is uploaded to `s3://<deploy.sagemaker_bucket>/ltr/models/<model.name>-<unix time>/model.tar.gz`.
- The endpoint is named `<model.name>-endpoint`.

## `features.json`

A JSON array of feature names. The endpoint uses it only when the model file has no feature names.

```json
["relevancy", "bm25_name", "bm25_name_rank", "view_count"]
```

## Dataset serving file

`ltr:aggregate` deletes the old `<modelling_dataset_path without .csv>.serving.json` after build and enrichment. It saves the CSV, then writes a new serving file next to it. The file holds the feature transform steps under `feature_transforms` and the one-hot column names under `one_hot_columns`. Both keys are required. The value of each key is a list, which can be empty.

Local and SageMaker deploys read this file before saving the model. If a local file is missing or S3 returns `NoSuchKey`, deploy raises `Ltr::ConfigurationError` and says to run `ltr:aggregate` again. Run it for any existing dataset that lacks the combined file. A file that omits either key raises `KeyError` before deploy changes the model.

For an S3 dataset, the runner needs `s3:PutObject` and `s3:DeleteObject` to write and clear the serving file. It needs `s3:GetObject` to read it. If the runner lacks `s3:ListBucket` on the dataset bucket, S3 can return `AccessDenied` for a missing key. Deploy passes `AccessDenied` through. It does not treat it as a missing file.

## Feature transforms

The feature transforms that training applied, in the order it applied them. The list is empty when `feature_transformations` is not set. The scorer applies them to every value the request sends, including feature-store features. It does not apply them to a value it reads from the feature store, in either backend, because the store is built from the transformed dataset. A `z_score` step carries the mean and the standard deviation from the training data.

```json
[
  { "feature": "view_count", "transform": "log1p" },
  { "feature": "view_count", "transform": "z_score", "mean": 4.1, "std": 1.7 }
]
```

Deploy copies the steps from the [dataset serving file](#dataset-serving-file) to the XGBoost attribute `feature_transforms` as a JSON string. `LocalReranker` and `inference.py` read the attribute when they load the model. A model saved without the attribute has no steps.

## One-hot columns

A JSON array of the one-hot column names that `ltr:aggregate` made, such as `["query_type_brand", "query_type_freehand"]`. The scorer treats these columns as `0`, not as missing, when the request and the feature store leave them out. The `0` goes through the feature transform steps once.

Deploy copies the names from the [dataset serving file](#dataset-serving-file) to the XGBoost attribute `one_hot_columns` as a JSON string. `LocalReranker` and `inference.py` read the attribute when they load the model. A model saved without the attribute has no names.

## Feature store JSON

The feature store holds per-document values that are not known at search time.
`Ltr::Deploy::FeatureStoreDeployer` builds it from the modelling dataset.
It maps each feature name to an object of doc id to value.

```json
{
  "view_count": { "prodA": 340.0, "prodB": 12.0 },
  "purchase_count": { "prodA": 21.0 }
}
```

- The features come from `feature_store.features`, or from SSM when SSM is enabled.
- The dataset must have the `doc_id_field` column and a column for each feature. The build raises a `RuntimeError` that names the missing columns when one is absent.
- Doc ids come from the `doc_id_field` column. The first row for a doc id supplies its values.
- Empty cells, `NaN`, and blank doc ids are skipped. A doc id with no value for a feature has no entry under that feature.
- Number-like text becomes a float. Other text stays text.
- The map is built in memory. Nothing is written to disk or uploaded on its own.
- When `feature_store.include_in_deployment` is `true`, the SageMaker deployment also bundles the file as `code/feature_store.json` in the model archive.
- When it is `true`, the local deployment stores the same map in the model file as a compact JSON string in the attribute `feature_store`, before it saves the model. It removes the attribute from the booster after the save. `LocalReranker` reads the attribute when it loads the model, so a new model is never served with an old store. The model file grows by the size of the JSON, and the store is in memory twice while the model is loaded. A model saved without the attribute has no store.
- Both deployers build the store without an upload. They need `feature_store.features` and the dataset. They need no `deploy.sagemaker_bucket`.
