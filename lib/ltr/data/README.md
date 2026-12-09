# `lib/ltr/data`

This directory provides data helpers for the gem's pipelines. It reads modelling datasets into dataframes and stores rows while building datasets. Callers use `Ltr::Data::DatasetLoader.load` to load a dataset. The classes live in the `Ltr::Data::` namespace.

## Subfolders

| Folder | Purpose |
|---|---|
| `csv/` | How a dataset's columns are typed during the single parsing pass, and why the typing is not a `CSV` converter. |

## Files

| File | Purpose |
|---|---|
| `csv.rb` | Reads modelling datasets from local disk or S3 (with gzip fallback) and standardizes `"NaN"` strings to `Float::NAN`. |
| `dataframe.rb` | Builds grouped XGBoost matrices and sorts dataset splits by query ID. Within a query it sorts rows by `original_position` and puts `NaN` last, because row order can affect training. Groups predictions and labels by query. |
| `dataset_loader.rb` | Loads a dataset via `Csv`, standardizes NaNs, and validates the required ranking columns (`qid`, `label`, `split`) are present. |
| `row_store.rb` | Mutable column-oriented row store that accumulates rows during dataset building and exports to a `Rover::DataFrame` on demand. |
| `split_cache.rb` | Caches sorted split rows and query group sizes for reuse. |
| `splits.rb` | Names the dataset splits and resolves each configured split against the available rows. Falls back to `test` with a warning when the configured split is absent. Raises `Ltr::InvalidDatasetError` when `test` is absent too. Validates `dataset_builder.split_ratios`. |
