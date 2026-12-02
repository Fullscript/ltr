# `lib/ltr/dataset_aggregation/dataset_builder`

The internals of `Ltr::DatasetAggregation::DatasetBuilder`: the shared `Context` value object that carries configuration and mutable state between build steps, and the ordered `steps/` that transform raw UBI data into a labelled train/test dataset. Everything here lives in the `Ltr::DatasetAggregation::DatasetBuilder::` namespace.

## Subfolders

| Folder | Purpose |
|---|---|
| `steps/` | The ordered pipeline step classes that clean, aggregate, label, filter, and split the data. |

## Files

| File | Purpose |
|---|---|
| `context.rb` | Value object holding configuration (id fields, split ratio, seed, etc.) and mutable state such as accumulated feature names, shared across every build step. |
