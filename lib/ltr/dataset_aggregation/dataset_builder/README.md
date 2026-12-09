# `lib/ltr/dataset_aggregation/dataset_builder`

This directory holds the dataset builder's shared state and steps. It takes User Behavior Insights (UBI) queries and events and produces labelled rows. Each row is assigned to one of the `train`, `val` and `test` splits. Call `Ltr::DatasetAggregation::DatasetBuilder.call` to run the builder. The classes live in the `Ltr::DatasetAggregation::DatasetBuilder::` namespace.

## Subfolders

| Folder | Purpose |
|---|---|
| `steps/` | The ordered pipeline step classes that clean, aggregate, label, filter, and split the data. |

## Files

| File | Purpose |
|---|---|
| `context.rb` | Holds config settings and shared state for the build steps. |
