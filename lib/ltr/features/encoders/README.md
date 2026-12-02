# `lib/ltr/features/encoders`

Categorical feature encoders within the `Ltr::Features` namespace, used to turn non-numeric feature columns into a numeric representation the model can consume.

## Files

| File | Purpose |
|---|---|
| `feature_encoder.rb` | One-hot encodes string-valued categorical features, replacing each string column with 0/1 indicator columns per distinct value. |
| `enriched_column_encoder.rb` | Runs `FeatureEncoder` on the text columns that a dataset enricher added, and leaves the build columns such as `split` alone. The pipeline calls it after the enricher. |
