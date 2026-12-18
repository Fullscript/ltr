# `lib/ltr/features`

This directory prepares features for training and inference. It takes scores and categorical values and produces derived and encoded features. `Ltr::Features::FeatureEngineering` provides methods for dataset rows and inference items. The classes live in the `Ltr::Features::` namespace.

## Subfolders

| Folder | Purpose |
|---|---|
| `encoders/` | Categorical feature encoding (one-hot encoding of string-valued features). |

## Files

| File | Purpose |
|---|---|
| `feature_engineering.rb` | Derives rank and relative-score features per query. A missing score gets NaN. `engineer_features_for_items` adds the derived fields to an inference item list and clamps an infinite score first. `validate_methods!` rejects an unknown method. `derived_feature_names` returns the names the methods would add. `engineerable?` says whether a feature can get derived features. |
| `feature_transformer.rb` | Applies configured `log1p`, `sqrt` and `z_score` steps to dataset rows. The `z_score` mean and standard deviation skip `NaN`. Keeps the steps it applied. |
| `float32_range.rb` | Clamps a number to plus or minus the float32 maximum. `NaN` and `nil` stay as they are. Serving uses it so an infinite or too large value is scored, because XGBoost rejects an infinity in the matrix. |
| `transform_steps.rb` | Applies saved transform steps to one value. `FeatureTransformer` and `LocalReranker` both use it, and the Python scorer mirrors it. |
| `transform_store.rb` | Manages the [`.serving.json` file](../../../docs/features.md#feature-transforms) next to the modelling dataset. Copies the transform steps and one-hot column names into the model file as attributes. The file can also hold `fallback_feature_totals`, the values for documents with no train rows. |
