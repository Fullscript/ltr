# Metrics

This page explains the five ranking metrics that the gem uses to score a trained model: `ndcg`, `precision`, `map`, `mrr` and `recall`. It covers which config keys take a metric name, how the gem turns the scores of single queries into one number, and the formula for each metric. [Relevance grades](relevance-grades.md) explains which documents count as relevant for `map`, `mrr`, `precision` and `recall`.

## Glossary

| Term | Meaning |
|---|---|
| DCG, IDCG | Discounted Cumulative Gain adds up each document's gain times `1 / log2(rank + 1)`. IDCG is the DCG of the best possible (or Ideal) order for the query. |
| Gain | The amount a document adds to DCG before the rank discount. With `ndcg_exp_gain: false`, as in the shipped config, the gain is the label. Otherwise it is `2^label - 1`. |
| `label` | The target value for training the model. |
| NDCG | Normalized DCG, which is DCG divided by IDCG. It runs from 0 to 1. |
| `qid` | The id of one query group. The gem numbers the kept groups from 1 with no gaps, after `min_documents_per_query` drops the small ones. |
| Relevance grade | The `label` at or above which a document counts as relevant for `map`, `mrr`, `precision` and `recall`. It comes from `evaluation.min_relevance_grade`, or from `evaluation.min_relevance_percentile`. `ndcg` does not use it. |
| Shipped | The value in `lib/ltr/configuration/example_config.yml`. It can differ from the value the code uses when the key is missing. |

The full list is in the [glossary](glossary.md).

## Config keys that take a metric name

Three config keys take a metric name, and the table gives the rule for each one. `model.hyperparameters.eval_metric`, shipped as `ndcg@12`, is a separate setting that XGBoost computes during training for early stopping, as [Config](config.md#evaluation) explains. [Data splits](data-splits.md#which-split-each-stage-reads) says which split each key is scored on.

| Key | Shipped value | What it does | Rule |
|---|---|---|---|
| `evaluation.metrics` | `map@10`, `mrr@10`, `ndcg`, `ndcg@5`, `ndcg@12`, `precision`, `precision@5` and `recall@5` | Lists the metrics that `ltr:train` reports | No default. It must be a non-empty list when the `evaluation` section is set. The config load does not check the names, so `ltr:train` rejects a wrong name when it scores the model. |
| `deploy.metric` | `ndcg` | Picks the metric that both deploys compare with `deploy.minimum_metric_value` | No default. When `deploy.enabled` or `deploy.local` is `true`, it is required and must be one of `evaluation.metrics`. The config load does not check the name in any other way. |
| `optimization.metric_to_optimize` | `ndcg@12` | Scores every `ltr:optimize` trial | No default, and `ltr:optimize` raises an error when it is missing. The config load rejects a name that is not valid. |

## How query scores are averaged

The gem scores one split at a time (train, test, val), and the table lists the steps it takes to turn the documents of that split into one number for each metric.

| Step | What the gem does |
|---|---|
| Group the rows | It puts the rows of the split into one group for each `qid`, so each group holds the documents of one query. |
| Rank each query | It sorts the documents of each query by the model's score, with the highest score at rank 1. For `map`, `mrr`, `precision` and `recall`, documents with equal scores come out in no fixed order. For `ndcg`, documents with equal scores share the average of their gains, so their order does not change the score. This is the tie rule of [scikit-learn's `ndcg_score`](https://scikit-learn.org/stable/modules/generated/sklearn.metrics.ndcg_score.html). |
| Score each query | It computes each metric for each query and rounds it to 4 decimals. |
| Average the queries | It reports the mean over all queries, rounded to 4 decimals. Every query counts the same however many documents it has. A query with no relevant document counts as 0.0 for `map`, `mrr`, `precision` and `recall`. For `ndcg` it counts as 0.0 when no document in the top `k` has a label above 0. |

## Formulas

Each formula scores one query. $`n`$ is the number of documents in the query. $`k`$ comes from the `@k` in the metric name, and it is $`n`$ when the name has no `@k`. $`m = \min(k, n)`$ is the number of ranks a metric looks at. The labels come from the `label` column of the scored split. A document is relevant when its label is at least the [relevance grade](relevance-grades.md).

### Gain

The gain is what one document is worth before its rank counts. Set `model.hyperparameters.ndcg_exp_gain: false` for linear gain, which is the shipped value, or `true` for exponential gain. The reported NDCG uses the gain the model trained with.

```math
\mathrm{gain}(\ell) = \begin{cases} \ell & \text{with linear gain (shipped)} \\ 2^{\ell} - 1 & \text{with exponential gain} \end{cases}
```

- $`\ell`$ is the label of one document.

Linear gain is the label itself, and both forms give a higher gain to a higher label.

### DCG and NDCG

DCG adds up the gain of each document in the top $`m`$ ranks. It divides each gain by $`\log_2(i + 1)`$, which grows with the rank $`i`$, so a document counts less the lower it sits. NDCG divides DCG by IDCG, which is the DCG of the same labels sorted from highest to lowest.

```math
\mathrm{DCG}@k = \sum_{i=1}^{m} \frac{\mathrm{gain}(\mathit{rel}_i)}{\log_2(i + 1)}
\qquad
\mathrm{NDCG}@k = \begin{cases} \dfrac{\mathrm{DCG}@k}{\mathrm{IDCG}@k} & \text{when } \mathrm{IDCG}@k \neq 0 \\ 0.0 & \text{when } \mathrm{IDCG}@k = 0 \end{cases}
```

- $`\mathit{rel}_i`$ is the label of the document at rank $`i`$, with ranks starting at 1.
- $`\mathrm{IDCG}@k`$ is $`\mathrm{DCG}@k`$ of the labels sorted from highest to lowest.

NDCG is high when the documents with high labels sit near the top. An NDCG of 1.0 means the model put the documents in the best order. An NDCG near 0 means the documents with high labels sit low, or outside the top $`k`$. A label that is not a number raises `ArgumentError`.

With labels of 0 or more, NDCG runs from 0.0 to 1.0. Both forms of gain are 0 or more for such a label, so DCG is 0 or more. IDCG gives the largest gains the largest discounts, so no order of the same labels has a larger DCG than IDCG.

```math
0 \le \mathrm{DCG}@k \le \mathrm{IDCG}@k
```

[Training objective](training-objective.md#dcg-discount-and-idcg) works through DCG and IDCG for one query.

### Precision

The precision, $`\mathrm{Precision}@k`$, is the share of the top $`k`$ documents that are relevant. A low value means the top $`k`$ holds many documents that are not relevant.

```math
\mathrm{Precision}@k = \frac{1}{k} \sum_{i=1}^{m} \mathit{hit}_i
```

- $`\mathit{hit}_i`$ is 1 when the document at rank $`i`$ is relevant, else 0.

### Average precision

The average precision, $`\mathrm{AP}@k`$, adds up the precision at $`i`$, $`P(i)`$, at each rank that holds a relevant document, then divides by every relevant document in the query. It is high when the relevant documents sit at the top. `map` is the mean average precision, which is the mean of $`\mathrm{AP}@k`$ over the queries.

```math
P(i) = \frac{1}{i} \sum_{j=1}^{i} \mathit{hit}_j
\qquad
\mathrm{AP}@k = \frac{1}{R} \sum_{i=1}^{m} \mathit{hit}_i \, P(i)
```

- $`\mathit{hit}_i`$ is 1 when the document at rank $`i`$ is relevant, else 0.
- $`P(i)`$ is the precision at $`i`$, which is the share of the top $`i`$ documents that are relevant.
- $`R`$ is the number of relevant documents in the whole query. $`\mathrm{AP}@k`$ is 0.0 when $`R`$ is 0.

### Reciprocal rank

The reciprocal rank, $`\mathrm{RR}@k`$, is 1 divided by the rank of the first relevant document. It is 1.0 when the top document is relevant, and 0.5 when the first relevant document is at rank 2. `mrr` is the mean reciprocal rank, which is the mean of $`\mathrm{RR}@k`$ over the queries.

```math
\mathrm{RR}@k = \frac{1}{r}
```

- $`r`$ is the rank of the first relevant document in ranks 1 to $`m`$. $`\mathrm{RR}@k`$ is 0.0 when there is none.

### Recall

The recall, $`\mathrm{Recall}@k`$, is the share of the query's relevant documents that appear in the top $`k`$. A low value means many relevant documents sit below rank $`k`$.

```math
\mathrm{Recall}@k = \frac{1}{R} \sum_{i=1}^{m} \mathit{hit}_i
```

- $`\mathit{hit}_i`$ is 1 when the document at rank $`i`$ is relevant, else 0.
- $`R`$ is the number of relevant documents in the whole query. $`\mathrm{Recall}@k`$ is 0.0 when $`R`$ is 0.

## Scoring one query with every metric

In the example below, a made-up query has five documents. The table lists them in the order the model ranked them, highest score first. With a relevance grade of 0.5, Magnesium glycinate and Magnesium oxide are relevant, so $`R`$ is 2.

| Rank | Product | Label | Relevant |
|---|---|---|---|
| 1 | Fish oil | 0.2 | No |
| 2 | Magnesium glycinate | 0.8 | Yes |
| 3 | Zinc | 0.1 | No |
| 4 | Magnesium oxide | 0.6 | Yes |
| 5 | Vitamin D3 | 0.0 | No |

The table below scores that order with each metric twice, once on the top 3 documents and once on all five. The scores come from `Ltr::Metrics::Metrics` run on these labels.

| Metric | Top 3 documents (`@3`) | All documents (no `@k`) | Reason |
|---|---|---|---|
| Normalized discounted cumulative gain (`ndcg`) | 0.5903 | 0.7666 | `@3` leaves Magnesium oxide (0.6) out of DCG, but IDCG@3 still counts 0.8, 0.6 and 0.2. |
| Precision (`precision`) | 0.3333 | 0.4000 | One of the top 3 documents and two of all 5 are relevant. |
| Mean average precision (`map`) | 0.2500 | 0.5000 | `@3` finds one relevant document, at rank 2 with $`P(2) = 0.5`$, and still divides by $`R = 2`$. |
| Mean reciprocal rank (`mrr`) | 0.5000 | 0.5000 | The first relevant document is at rank 2 in both. |
| Recall (`recall`) | 0.5000 | 1.0000 | The top 3 documents hold one of the 2 relevant documents, and all five hold both. |

## How the metrics differ

The table compares the five metrics on the relevance grade, on a `k` larger than the query, and on a query with no relevant document.

| Metric | Uses the relevance grade | When `k` is larger than the number of documents | Score of a query with no relevant document |
|---|---|---|---|
| Normalized discounted cumulative gain (`ndcg`) | No | Same as no `@k` | 0.0 when no document in the top `k` has a label above 0 (without `@k`, when every label is 0), otherwise above 0 |
| Precision (`precision`) | Yes | Still divides by `k` | 0.0 |
| Mean average precision (`map`) | Yes | Same as no `@k` | 0.0 |
| Mean reciprocal rank (`mrr`) | Yes | Same as no `@k` | 0.0 |
| Recall (`recall`) | Yes | 1.0 when $`R`$ is above 0 | 0.0 |

Two of the metrics can't reach 1.0 for some queries. Average precision adds one $`P(i)`$ for each relevant document in the top $`m`$, and each $`P(i)`$ is at most 1. The top $`m`$ holds at most $`\min(m, R)`$ relevant documents. But average precision divides the sum by $`R`$, which counts every relevant document in the query. So when $`R`$ is larger than $`m`$, the score stays below 1.0. Precision divides by $`k`$, but at most $`\min(m, R)`$ of the top $`m`$ documents are relevant.

```math
\mathrm{AP}@k \le \frac{\min(m, R)}{R}
\qquad
\mathrm{Precision}@k \le \frac{\min(m, R)}{k}
```

So a query with 3 relevant documents scores at most 0.6667 on `map@2`, and a query with 3 documents scores at most 0.6 on `precision@5`. Without `@k`, recall and precision do not depend on the model's order. Recall is then 1.0 for every query with a relevant document, and precision is the share of relevant documents.
