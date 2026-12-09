# Data splits

This page explains how the gem divides a dataset by query and how to choose which data the training and evaluation stages use.

## How queries are split

The gem puts every row with the same `user_query` in one split. The splits are `train`, `val` and `test`.

`dataset_builder.should_shuffle_data` defaults to `true` and shuffles the queries using `seed`, which defaults to `1967`. Set `dataset_builder.should_shuffle_data: false` to keep their order.

`dataset_builder.split_ratios` sets the share of queries for each split. The table shows the defaults and how the gem assigns the queries. The example config uses the same shares.

| Split | Default share | Queries assigned |
|---|---|---|
| `train` | 70% of queries | The share of all queries rounded to a whole query. |
| `val` | 15% of queries | The share of all queries rounded to a whole query, up to the number of queries left. |
| `test` | 15% of queries | All queries left after `train` and `val`. |

See [Config](config.md#dataset_builder) for the rules for setting the shares.

## Which split each stage reads

The table shows the split each stage uses and the config key that selects it. Each key accepts `train`, `val` or `test`.

| Stage | Config key | Default split |
|---|---|---|
| Fit the model | None | `train` |
| Score trials that choose features and model settings | `optimization.split` | `val` |
| Monitor the score used to stop training early | `training.early_stopping_split` | `test` |
| Report the trained model's metrics | `evaluation.split` | `test` |

The example config uses these defaults. The default early stopping and evaluation stages share `test`. A configured stage can also use `train`, so evaluation can include queries used to fit the model. See [Optimization](optimization.md) for the search and [Metrics](metrics.md) for evaluation.

A configured split can have no rows when the dataset has too few queries. The table shows what happens for early stopping, optimization and evaluation.

| Available rows | Result |
|---|---|
| The configured split has rows | The stage uses that split. |
| The configured split has no rows and `test` has rows | The stage uses `test` and logs a warning. |
| Neither the configured split nor `test` has rows | The gem raises `Ltr::InvalidDatasetError`. |

Choose different splits for the stages when they need separate queries. Set `dataset_builder.split_ratios` to give each chosen split a share of the queries. Rebuild the dataset after changing the ratios.
