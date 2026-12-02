# Data splits

The dataset carries three splits: `train`, `val` and `test`. By the end of this page, you will know why every row for a query is put in the same split, how `split_ratios` and the top-level `seed` set the size of each split, and which config key picks the split that each stage reads.

## How queries are split

`SplitAssigner` groups the rows by `user_query`, so every row for a query is put in the same split. The model is therefore never tested on a query that it trained on. Two `qid` values that differ only in `additional_qid_fields` have the same query text, so they also share a split.

With `should_shuffle_data: true`, the queries are shuffled with the top-level `seed` before they are cut by `split_ratios`. The shipped ratios are 0.7, 0.15 and 0.15. `test` takes whatever queries are left after the `train` and `val` counts are rounded.

## Which split each stage reads

The diagram shows the shipped choices, and the table names the key that sets each one.

```mermaid
flowchart TB
    Q["All queries"] -->|"shuffle with seed 1967"| S["Shuffled queries"]
    S --> TR["70% train"]
    S --> VA["15% val"]
    S --> TE["15% test"]
    TR --> FIT["Fit the trees"]
    VA --> OPT["Feature and hyperparameter search"]
    TE --> ES["Early stopping"]
    TE --> REP["Reported metrics"]
```

| Stage | Config key | Shipped value |
|---|---|---|
| Fit the trees | always `train` | `train` |
| Feature and hyperparameter search | `optimization.split` | `val` |
| Early stopping | `training.early_stopping_split` | `test` |
| Reported metrics | `evaluation.split` | `test` |

If a configured split has no rows, the gem falls back to `test` and logs a warning. If `test` has no rows either, it raises `InvalidDatasetError`. See [Config](config.md#training).
