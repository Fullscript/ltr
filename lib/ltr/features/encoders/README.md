# `lib/ltr/features/encoders`

This directory encodes categorical features for the model. It takes text columns and replaces them with numeric indicator columns. `Ltr::Features::FeatureEncoder` encodes dataset rows and `Ltr::Features::EnrichedColumnEncoder` handles enriched columns. Both classes live in the `Ltr::Features::` namespace.

## Files

| File | Purpose |
|---|---|
| `feature_encoder.rb` | One-hot encodes string-valued categorical features, replacing each string column with 0/1 indicator columns per distinct value. |
| `enriched_column_encoder.rb` | Runs `FeatureEncoder` on the text columns that a dataset enricher added, and leaves the build columns such as `split` alone. The pipeline calls it after the enricher. |
