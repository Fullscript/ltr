# `lib/ltr/data`

Low-level data primitives shared across the gem's pipelines. These `Ltr::Data` classes read and validate modelling datasets, provide `Rover::DataFrame` helpers for XGBoost ranking, and offer an efficient column-oriented row store used while building datasets before export.

## Subfolders

| Folder | Purpose |
|---|---|
| `csv/` | How a dataset's columns are typed during the single parsing pass, and why the typing is not a `CSV` converter. |

## Files

| File | Purpose |
|---|---|
| `csv.rb` | Reads modelling datasets from local disk or S3 (with gzip fallback) and standardizes `"NaN"` strings to `Float::NAN`. |
| `dataframe.rb` | DataFrame helpers for ranking: builds grouped XGBoost DMatrices, sorts/splits by query id, orders each query group by `original_position` with missing positions last, and groups predictions and labels per query. |
| `dataset_loader.rb` | Loads a dataset via `Csv`, standardizes NaNs, and validates the required ranking columns (`qid`, `label`, `split`) are present. |
| `row_store.rb` | Mutable column-oriented row store that accumulates rows during dataset building and exports to a `Rover::DataFrame` on demand. |
| `split_cache.rb` | Memoizes a split's sorted rows and query-group sizes so a run sorts each split once instead of once per reader. |
| `splits.rb` | The canonical split names (`train`/`val`/`test`) and the resolution of a configured split role against what a dataset actually carries, falling back to `test` with a warning when the dataset predates `val`; also validates that a `dataset_builder.split_ratios` hash names every split and sums to 1. |
