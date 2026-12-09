# Relevance grades

This page explains how to choose the relevance grade that decides which documents count as relevant when the gem scores a model. It also explains how a percentile sets that grade from the data and what to consider when comparing scores across splits. [Metrics](metrics.md) explains which metrics use the grade.

## Glossary

| Term | Meaning |
|---|---|
| Data split | One of `train`, `val` and `test`. Every row for a `user_query` goes into the same split. |
| `label` | The target value for training the model. |
| Relevance grade | The `label` at or above which a document counts as relevant for `map`, `mrr`, `precision` and `recall`. It comes from `evaluation.min_relevance_grade`, or from `evaluation.min_relevance_percentile`. `ndcg` does not use it. |

The full list is in the [glossary](glossary.md).

## Setting the grade

The table shows how to set a fixed grade or a relevance percentile, which the gem uses to choose a grade from the labels of the split it scores.

| Config key | Default | Example config | Rule |
|---|---|---|---|
| `evaluation.min_relevance_grade` | Unset | Unset | Set a fixed label value for the grade. It takes precedence over the percentile. |
| `evaluation.min_relevance_percentile` | Unset | `60` percent | Set a number above 0 and below 100 percent. A value outside that range or a non-numeric value raises `Ltr::ConfigurationError` when the config loads, even if a fixed grade is set. |

Set at least one key. Scoring raises `ArgumentError` when neither has a value, even if the chosen metric does not use the grade. [Label transformers](label-transformers.md) explains how labels are made.

## Choosing a grade from a percentile

The gem looks at the labels of all documents in the scored split, across all queries. `evaluation.min_relevance_percentile` limits how many of those documents can count as relevant. With a percentile of `60`, at most 40% of them can be relevant. In general, the limit is `100 - min_relevance_percentile` percent.

The gem picks the grade in three steps:

1. It goes through the label values from lowest to highest.
2. For each value, it works out the share of documents whose label is that value or higher.
3. The grade is the first value whose share is within the limit.

If no value is within the limit, the grade is the highest label value. This happens when too many documents share the highest label. Every document with that label still counts as relevant, so the share of relevant documents is above the limit.

In this made-up example, `evaluation.min_relevance_percentile` is `60`, so the limit is 40%.

| Labels in the split | Grade | Relevant documents |
|---|---|---|
| `0.0, 0.0, 0.1, 0.3, 0.3, 0.3, 0.5, 0.7, 0.9, 1.2` | `0.5` | 4 of 10 documents (40%) |
| `0.0, 0.1, 0.3, 0.5, 0.7, 0.9, 0.9, 0.9, 0.9, 0.9` | `0.9` | 5 of 10 documents (50%) |

The gem logs the chosen grade and the share of relevant documents for each scored split.

## Comparing scores across splits

A percentile can give each split a different grade because the gem chooses it from that split's labels. The same label can therefore count as relevant in one split and not in another. Check the logged grades before comparing scores across splits. Set `evaluation.min_relevance_grade` when the same fixed threshold is needed across splits. [Data splits](data-splits.md#which-split-each-stage-reads) explains which split each stage scores.
