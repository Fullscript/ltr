# Training objective

The gem trains with XGBoost's `rank:ndcg` objective, which is LambdaMART. By the end of this page, you will know how LambdaMART weights its training pairs, which hyperparameters shape that weighting, and why the labels require `ndcg_exp_gain: false`. [Learning to rank](learning-to-rank.md#query-groups-qid) shows how the pairs come from `qid` groups.

## Glossary

| Term | Meaning |
|---|---|
| DCG, IDCG | Discounted Cumulative Gain adds up each document's gain times `1 / log2(rank + 1)`. IDCG is the DCG of the best possible (or Ideal) order for the query. |
| Gain | The amount a document adds to DCG before the rank discount. With `ndcg_exp_gain: false`, as in the shipped config, the gain is the label. Otherwise it is `2^label - 1`. |
| Hyperparameter | A training setting that the model does not learn from the data, such as `max_depth` or `learning_rate`. The config keeps them under `model.hyperparameters`. `ltr:optimize` searches for better values. |
| `label` | The target value for training the model. |
| LambdaMART | The pairwise ranking method behind the XGBoost `rank:ndcg` objective. |
| NDCG | Normalized DCG, which is DCG divided by IDCG. It runs from 0 to 1. |
| `qid` | The id of one query group. The gem numbers the kept groups from 1 with no gaps, after `min_documents_per_query` drops the small ones. |
| XGBoost | The gradient-boosted tree library that trains the model and scores the candidates. The gem uses its `rank:ndcg` objective. |

The full list is in the [glossary](glossary.md).

## DCG, discount and IDCG

DCG adds up each document's gain times the discount of its rank. The discount depends only on the rank.

```math
\mathrm{discount}(i) = \frac{1}{\log_2(i + 1)}
```

- $`i`$ is the rank of a document in the query, starting at 1.

The discount is 1.0 at rank 1 and gets smaller at each rank below it, so a document counts less the lower it sits. NDCG divides DCG by IDCG, so it runs from 0 to 1. With the shipped `ndcg_exp_gain: false`, the gain of a document is its label. [Metrics](metrics.md#formulas) has the full formulas.

In the example below, the diagram scores one made-up query with three documents. The model puts Fish oil first, although Vitamin D3 has the highest label. Each line shows a document's label times the discount of its rank.

```mermaid
---
config:
  flowchart:
    wrappingWidth: 480
---
flowchart TB
    M["<b>Model order</b><br>1. Fish oil (0.2) × 1.0000 = 0.2000<br>2. Vitamin D3 (0.8) × 0.6309 = 0.5047<br>3. Vitamin D3 with K2 (0.5) × 0.5000 = 0.2500"] --> DCG["DCG = 0.9547"]
    I["<b>Best order</b><br>1. Vitamin D3 (0.8) × 1.0000 = 0.8000<br>2. Vitamin D3 with K2 (0.5) × 0.6309 = 0.3155<br>3. Fish oil (0.2) × 0.5000 = 0.1000"] --> IDCG["IDCG = 1.2155"]
    DCG --> N("NDCG = 0.9547 / 1.2155 = 0.7855")
    IDCG --> N

    classDef default fill:#f7f7f7,stroke:#525b66,stroke-width:1.5px,color:#1f2937
```

## How LambdaMART weights a pair

For each query, LambdaMART pairs up documents that share a `qid` and have different labels. Each boosting round adds a tree fitted to the gradients of these pairs. For each pair, the gradient step raises the `score` of the document with the higher label and lowers the `score` of the other one. LambdaMART weights each pair by how much NDCG would change if the two documents swapped places, so it compares documents two at a time but takes each weight from the whole ranked list. The [XGBoost learning-to-rank tutorial](https://xgboost.readthedocs.io/en/stable/tutorials/learning_to_rank.html) describes the objective and its parameters.

The change in NDCG for a pair comes from the labels of the two documents, the ranks the model gave them and the IDCG of their query.

```math
\Delta\mathrm{NDCG}_{ab} = \frac{\left| \mathrm{gain}(\ell_a) - \mathrm{gain}(\ell_b) \right| \cdot \left| \mathrm{discount}(i_a) - \mathrm{discount}(i_b) \right|}{\mathrm{IDCG}}
```

- $`a`$ and $`b`$ are the two documents of the pair.
- $`\ell_a`$ and $`\ell_b`$ are their labels, and $`\mathrm{gain}`$ is the label itself with the shipped `ndcg_exp_gain: false`.
- $`i_a`$ and $`i_b`$ are their ranks in the model's order.
- $`\mathrm{IDCG}`$ is the IDCG of their query.

A pair gets more weight when the gap between its labels is larger, and when the gap between the discounts of its two ranks is larger. The chart shows the discount for ranks 1 to 20. It falls fastest at the top of the list.

```mermaid
---
config:
  xyChart:
    height: 320
  themeVariables:
    xyChart:
      backgroundColor: "#ffffff"
      titleColor: "#1f2937"
      xAxisLabelColor: "#1f2937"
      xAxisTitleColor: "#1f2937"
      xAxisTickColor: "#525b66"
      xAxisLineColor: "#525b66"
      yAxisLabelColor: "#1f2937"
      yAxisTitleColor: "#1f2937"
      yAxisTickColor: "#525b66"
      yAxisLineColor: "#525b66"
      plotColorPalette: "#525b66"
---
xychart-beta
    title "Discount by rank"
    x-axis "Rank" [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20]
    y-axis "Discount" 0 --> 1
    bar [1.00, 0.63, 0.50, 0.43, 0.39, 0.36, 0.33, 0.32, 0.30, 0.29, 0.28, 0.27, 0.26, 0.26, 0.25, 0.24, 0.24, 0.24, 0.23, 0.23]
```

The discount drops by 0.3691 from rank 1 to rank 2, but by only 0.0037 from rank 19 to rank 20. So the same mistake costs far more near the top. In the example below, a made-up query has 20 documents with these labels in model order:

`0.2, 0.8, 0.7, 0.7, 0.6, 0.6, 0.5, 0.5, 0.5, 0.4, 0.4, 0.4, 0.4, 0.3, 0.3, 0.3, 0.3, 0.3, 0.2, 0.8`

The model makes the same mistake twice. It puts a 0.2 document above a 0.8 document at ranks 1 and 2, and again at ranks 19 and 20. IDCG for this query is 3.7769. The table swaps each pair in turn.

| Order | DCG | NDCG | Change in NDCG |
|---|---|---|---|
| As the model ranked it | 3.3135 | 0.8773 | |
| Ranks 1 and 2 swapped | 3.5349 | 0.9359 | +0.0586 |
| Ranks 19 and 20 swapped | 3.3157 | 0.8779 | +0.0006 |

Both pairs have the same label gap of 0.6, so the gap between their discounts sets their weights, and the top pair gets about 100 times the weight of the bottom pair. In the shipped config, the bottom pair gets no gradient at all, because `lambdarank_num_pair_per_sample: 12` only builds pairs that involve the top 12 positions, as the table below explains.

## Hyperparameters

These keys shape how LambdaMART weights its pairs. The gem passes them to XGBoost as they are, so a key that is left out takes XGBoost's default, which the [XGBoost parameter list](https://xgboost.readthedocs.io/en/stable/parameter.html#parameters-for-learning-to-rank-rank-ndcg-rank-map-rank-pairwise) gives. [Config](config.md#model) describes the rest of the `model` section.

| Key | Shipped value | Effect |
|---|---|---|
| `model.hyperparameters.objective` | `rank:ndcg` | Picks LambdaMART, with NDCG as the target. |
| `model.hyperparameters.ndcg_exp_gain` | `false` | Sets the gain of a document. When `false`, the gain is its label. When `true`, the gain is $`2^{\mathrm{label}} - 1`$. |
| `model.hyperparameters.lambdarank_num_pair_per_sample` | `12` | The gem keeps XGBoost's default `lambdarank_pair_method: topk`. Under `topk` this is a cutoff, not a sample size. Only pairs that involve the top positions up to the cutoff get a gradient. |
| `model.hyperparameters.lambdarank_unbiased` | `true` | When `true`, turns on XGBoost's position-debiasing option. XGBoost uses each row's index inside its query group as the position, and only for the first `lambdarank_num_pair_per_sample` rows. The gem sorts each group by `original_position` before training, and rows with no position come last. The index equals the display position minus 1 only for a group from one session with no gaps. A merged group holds several sessions, so its indices run past the display positions. |
| `model.hyperparameters.eval_metric` | `ndcg@12` | The metric that early stopping watches. |

## Linear gain for decimal labels

Exponential gain is meant for whole-number grades such as 0 to 4, where $`2^{\mathrm{label}} - 1`$ makes a perfect result worth far more than a good one. XGBoost rejects fractional labels when `ndcg_exp_gain` is `true`, with the error "label must be either 0 or positive integer". The gem's labels are continuous decimals, because each one is built from smoothed view, add-to-cart and purchase rates, as [Labels from behavior](labels-from-behavior.md) explains. So `ndcg_exp_gain: false` is a requirement, not a preference.

With linear gain, the label gap in the $`\Delta\mathrm{NDCG}`$ formula above is the plain difference of the two labels, so the weight of a pair grows in proportion to its label gap. In the [`qid` example](learning-to-rank.md#query-groups-qid), the Magnesium glycinate and Zinc pair has labels 0.8 apart. It counts more than a pair with labels 0.3 apart, such as Vitamin D3 and Vitamin D3 with K2, when both pairs sit at the same two ranks of queries with the same IDCG.
