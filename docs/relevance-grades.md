# Relevance grades

This page explains how the gem decides which documents count as relevant for mean average precision (`map`), mean reciprocal rank (`mrr`), `precision` and `recall`. These four metrics need a yes-or-no answer for each document, and a document is relevant when its label is at least the relevance grade. `ndcg` uses the labels as numbers and ignores the grade. After reading the page, you will be able to set the grade in the config and tell when two scores can be compared. [Metrics](metrics.md) has the formulas.

## Glossary

| Term | Meaning |
|---|---|
| Data split | One of `train`, `val` and `test`. Every row for a `user_query` goes into the same split. |
| `label` | The target value for training the model. |
| Label transformer | The class in `label_transformer.class` that turns `raw_label` into `label`. |
| Negative | A document with 0 impressions in every session of its query group. It is kept only when `dataset_builder.cascade_cutoff` is `false`. Its `raw_label` and `label` are 0. |
| Relevance grade | The `label` at or above which a document counts as relevant for `map`, `mrr`, `precision` and `recall`. It comes from `evaluation.min_relevance_grade`, or from `evaluation.min_relevance_percentile`. `ndcg` does not use it. |
| Shipped | The value in `lib/ltr/configuration/example_config.yml`. It can differ from the value the code uses when the key is missing. |

The full list is in the [glossary](glossary.md).

## Setting the grade

Two config keys set the grade, and the table gives the rule for each one.

| Key | Default | Shipped value | Rule |
|---|---|---|---|
| `evaluation.min_relevance_grade` | None | Not set | A fixed label value. A document is relevant when its label is at least this value. |
| `evaluation.min_relevance_percentile` | None | `60` | A number above 0 and below 100, which the gem turns into a grade from the labels of the split it scores. Any other value raises `Ltr::ConfigurationError` when the config loads. |

The table shows which grade the gem uses for each mix of the two keys.

| Keys set | Grade the gem uses |
|---|---|
| Both keys | `evaluation.min_relevance_grade` |
| Only `evaluation.min_relevance_percentile` | A grade worked out from the labels of the scored split, as the next section shows |
| Neither key | None. Scoring raises `ArgumentError`. `ltr:optimize` raises it too, even when `optimization.metric_to_optimize` is an `ndcg` metric. |
| Code that calls `Ltr::Metrics::MetricScores` directly | The `min_relevance_grade:` argument, which defaults to 1 |

A percentile suits labels whose scale can change. The shipped label transformer, `Ltr::DatasetAggregation::SqrtLabelTransformer`, gives labels that are continuous decimals. Their scale depends on `dataset_builder.conversion_rate_targets` and on the [label transformer](label-transformers.md), so a fixed grade such as 0.5 marks a different share of documents as relevant after either one changes. A percentile picks the grade from the labels themselves, so the relevant share stays tied to the share it asks for.

## How a percentile becomes a grade

The gem takes the labels of every document in the scored split, across all queries. With `dataset_builder.cascade_cutoff: false`, these include the label-0 negatives. The percentile $`p`$ is `evaluation.min_relevance_percentile`. The gem checks each distinct label value from lowest to highest, and the grade is the first value whose share of labels at or above it is at most $`(100 - p) / 100`$.

```math
\mathrm{grade} = \min \left\{ v : s(v) \le \frac{100 - p}{100} \right\}
\qquad
s(v) = \frac{\text{number of labels} \ge v}{N}
```

- $`v`$ is one distinct label value in the split.
- $`s(v)`$ is the share of the split's labels that are at or above $`v`$.
- $`N`$ is the number of documents in the split.
- $`p`$ is `evaluation.min_relevance_percentile`.

The grade is the lowest label that marks no more than the requested share of documents as relevant. With the shipped `60`, the requested share is $`(100 - 60) / 100 = 0.40`$, so at most 40% of the documents count as relevant.

In the example below, a split has ten made-up labels: three at 0.0, one at 0.1, three at 0.3, then 0.5, 0.7 and 0.9. The table checks each label value in turn with the shipped percentile of 60, and stops at the first value that fits.

| Label value | Documents at or above | Share at or above | At most 0.40? |
|---|---|---|---|
| 0.0 | 10 | 1.00 | No |
| 0.1 | 7 | 0.70 | No |
| 0.3 | 6 | 0.60 | No |
| 0.5 | 3 | 0.30 | Yes, so the grade is 0.5 |

A share of 0.40 of ten documents is 4 documents. Equal labels always fall on the same side of the grade, and the fourth-highest label, 0.3, ties with two others. So no grade makes exactly 4 of these documents relevant. The grade can't be 0.3, because 60% of the labels are at or above 0.3. So the grade is 0.5, and only 30% of the documents count as relevant.

The relevant share stays at or below the requested share in every case but one. When the highest label alone covers more than the requested share, no value fits, and the grade is the highest label. For example, with five made-up labels at 0.0 and five at 0.9, the grade is 0.9 and 50% of the documents count as relevant.

The gem logs each grade it picks in a line such as `Resolved min_relevance_percentile 60 to a label threshold of 0.5 (30.0% of 10 test documents relevant)`.

## Which split sets the grade

The gem works out the grade once for each scored split, from all the queries in it, and not once for each query. The table lists the split that sets the grade for each run. [Data splits](data-splits.md#which-split-each-stage-reads) lists the split each stage reads.

| Run | Split that sets the grade |
|---|---|
| The metrics that `ltr:train` reports | `evaluation.split` |
| The extra scores that `ltr:train` logs for `optimization.split`, when it differs from `evaluation.split` | `optimization.split` |
| Every `ltr:optimize` trial | `optimization.split` |

Each split gets its own grade, so the same label can count as relevant in one split and not in another. So don't compare `map`, `mrr`, `precision` or `recall` between two splits, such as validation against test. A fixed `evaluation.min_relevance_grade` is the same in every split, and `ndcg` ignores the grade, so those scores can be compared.
