# Label transformers

A label transformer turns `raw_label` into the `label` the model trains on. This page explains what label each built-in transformer writes, why `sqrt` spreads the training weight across more pairs, when to use a per-query transformer, and how to write your own. [Labels from behavior](labels-from-behavior.md) explains how `raw_label` is built.

## Glossary

| Term | Meaning |
|---|---|
| DCG, IDCG | Discounted Cumulative Gain adds up each document's gain times $`1 / \log_2(\text{rank} + 1)`$. IDCG is the DCG of the best possible (or Ideal) order for the query. |
| Gain | The amount a document adds to DCG before the rank discount. With `ndcg_exp_gain: false`, as in the shipped config, the gain is the label. Otherwise it is $`2^{\text{label}} - 1`$. |
| `label` | The target value for training the model. |
| LambdaMART | The pairwise ranking method behind the XGBoost `rank:ndcg` objective. |
| Negative | A document with 0 impressions in every session of its query group. It is kept only when `dataset_builder.cascade_cutoff` is `false`. Its `raw_label` and `label` are 0. |
| `qid` | The id of one query group. The gem numbers the kept groups from 1 with no gaps, after `min_documents_per_query` drops the small ones. |
| `raw_label` | The sum of `weight × smoothed rate` over the conversion-rate targets. It is the label before any transformer. |
| Shipped | The value in `lib/ltr/configuration/example_config.yml`. It can differ from the value the code uses when the key is missing. |

The full list is in the [glossary](glossary.md).

## Built-in transformers

`label_transformer.class` names the class. Every built-in class is in the `Ltr::DatasetAggregation::` namespace.

| Class | `label` | Fitted on |
|---|---|---|
| `SqrtLabelTransformer` | $`\sqrt{\text{raw\_label}}`$. Shipped default. | each row |
| `IdentityLabelTransformer` | `raw_label`. Used when `label_transformer.class` is blank or unset. | each row |
| `LogPlusOneLabelTransformer` | $`\ln(1 + \text{raw\_label})`$. | each row |
| `QuantileLabelTransformer` | An integer bucket from the quantiles of the raw labels above 0. It runs from 1 to `dataset_builder.label_quantiles - 1`. That is 9 with the shipped `label_quantiles` of `10`. A `raw_label` of 0 gets 0. | the whole dataset |
| `PerQueryMinMaxLabelTransformer` | Each query's raw labels rescaled so the lowest gets `low` and the highest gets `high`. The `range: [low, high]` setting sets them. The default is `[0, 1]`. | each query |
| `PerQueryKMeansLabelTransformer` | Each query's raw labels binned into integer grades from 0 to `groups - 1`, plus `offset`. | each query |

### Calculating the smoothed rate of a document

`LabelCreator` works out a smoothed rate for each document and each target in `dataset_builder.conversion_rate_targets`. The rate mixes the document's own counts with two numbers that belong to the target. The first is `nu`, which you set as `dataset_builder.conversion_rate_targets[].nu`. It has no default, and it must be a number above 0. The second is the prior, which the gem works out from the dataset and has no config key. The prior is the target's numerator total divided by its denominator total, over all the labelled rows. A document's smoothed rate for one target is:

```math
r = \frac{n + \mu \nu}{m + \nu}
```

- $`r`$ is the smoothed rate of the document.
- $`n`$ is the document's numerator count, such as `view_count`.
- $`m`$ is the document's denominator count. The default denominator is `impression_count`.
- $`\mu`$ is the target's prior.
- $`\nu`$ is the target's `nu`.

Take the four documents A to D from [Per-query transformers](#per-query-transformers), with the shipped targets `ctr`, `atcr` and `cvr`. Their numerators are `view_count`, `add_to_cart_count` and `purchase_count`, so the table calls them the view rate, the add-to-cart rate and the purchase rate. Each document has an `impression_count` of 10. So the labelled rows hold 40 impressions, 9 views, 3 add-to-carts and 1 purchase. Document D has no actions, so $`n = 0`$ for every target. `LabelCreator` gives D these rates:

| Target | `weight` | `nu` | Prior | D's numerator count | D's `impression_count` | Smoothed rate | `weight × rate` |
|---|---|---|---|---|---|---|---|
| View rate | 1 | 50 | 9 ÷ 40 = 0.225 | 0 | 10 | 0.1875 | 0.1875 |
| Add-to-cart rate | 2 | 100 | 3 ÷ 40 = 0.075 | 0 | 10 | 0.0682 | 0.1364 |
| Purchase rate | 3 | 150 | 1 ÷ 40 = 0.025 | 0 | 10 | 0.0234 | 0.0703 |
| D's `raw_label` | | | | | | | 0.3942 |

D has no actions, but its `raw_label` is above 0. Each prior is above 0, so $`\mu \nu`$ is above 0 and each of D's rates is above 0.

#### When is a `raw_label` 0?

A smoothed rate is 0 only when $`n = 0`$ and the prior is 0. A prior is 0 when no labelled row has the target's numerator action, or when the target's denominator total is 0. Take the four documents again, but with no purchase in any labelled row. The purchase rate prior is 0 ÷ 40 = 0, so D's purchase rate is 0. D's `raw_label` drops to 0.1875 + 0.1364 = 0.3239, and it stays above 0 because the other two priors are above 0. So a `raw_label` is 0 only when every target with a `weight` above 0 has a prior of 0. Then every labelled row has a `raw_label` of 0.

### The range of `raw_label`

`raw_label` adds up each target's `weight` times the document's smoothed rate for that target. Each smoothed rate is between 0 and 1, so `raw_label` is between 0 and the sum of the weights:

```math
\text{raw\_label} = \sum_{t} w_t \, r_t, \qquad 0 \le r_t \le 1, \qquad 0 \le \text{raw\_label} \le \sum_{t} w_t
```

- $`t`$ is one target in `dataset_builder.conversion_rate_targets`.
- $`w_t`$ is the `weight` of target $`t`$. It must be 0 or more.
- $`r_t`$ is the document's smoothed rate for target $`t`$, from [Calculating the smoothed rate of a document](#calculating-the-smoothed-rate-of-a-document).

A smoothed rate is never below 0, because every count and every prior is 0 or more. A smoothed rate is at most 1, because the top of the fraction $`(n + \mu \nu) / (m + \nu)`$ is never larger than the bottom. That holds for two reasons:

- `LabelCreator` raises `ArgumentError` when a row's numerator count is above its denominator count, so $`n \le m`$. A target that sets `allow_invariant_violation: true` gets a warning and no error, and its rates can go above 1.
- The prior is a numerator total divided by a denominator total. Each numerator count is at most its denominator count, so the prior is also at most 1, and $`\mu \nu \le \nu`$.

The table shows the largest amount each shipped target can add to `raw_label`:

| Target | `weight` | Largest smoothed rate | Largest amount added to `raw_label` |
|---|---|---|---|
| View rate | 1 | 1 | 1 |
| Add-to-cart rate | 2 | 1 | 2 |
| Purchase rate | 3 | 1 | 3 |
| Total | 1 + 2 + 3 = 6 | | 6 |

So with the shipped `conversion_rate_targets`, `raw_label` runs from 0 to 6. It reaches 6 only when all three smoothed rates are 1.

### Documents below the cascade cutoff

The cascade is the rule that decides which documents a user examined in a session. A cascade action is an action named as a `numerator` or a `denominator` in `dataset_builder.conversion_rate_targets`, other than `impression`. With the shipped targets, the cascade actions are `view`, `add_to_cart` and `purchase`. In each session, the [cascade cutoff](labels-from-behavior.md#cascade-impressions) is the deepest position with a cascade action. Each document at or above the cutoff gets an `impression_count` of 1. A session with no cascade action adds no rows.

In the example below, the search result has six documents. The session is made up. The user views P2 and adds P4 to the cart, so the cutoff is position 4.

| Position | Document | Cascade action | `impression_count` with `cascade_cutoff: true` | `impression_count` with `cascade_cutoff: false` |
|---|---|---|---|---|
| 1 | P1 | | 1 | 1 |
| 2 | P2 | `view` | 1 | 1 |
| 3 | P3 | | 1 | 1 |
| 4 | P4 | `add_to_cart` (cutoff) | 1 | 1 |
| 5 | P5 | | no row | 0 |
| 6 | P6 | | no row | 0 |

So the gem keeps the documents below the cutoff, with an `impression_count` of 0, only when `dataset_builder.cascade_cutoff` is `false`. The gem then adds up each document's rows over all the sessions of its query. If P5 was at or above the cutoff in another session of the query, its `impression_count` total is above 0, and it gets a label like any other row. A document whose `impression_count` total is 0 was below the cutoff in every session. These documents are the [negatives](labels-from-behavior.md#negatives). They skip the label step and the transformer. After the transformer runs, the gem appends them with a `raw_label` of 0 and a `label` of 0. [Config](config.md#label_transformer) lists the keys and their rules.

## Why `sqrt` is the default

With `ndcg_exp_gain: false` (shipped), the gain of a document is its label. The gain rule is in XGBoost's [`src/objective/lambdarank_obj.h`](https://github.com/dmlc/xgboost/blob/v3.4.0/src/objective/lambdarank_obj.h#L42-L60). LambdaMART weights a pair by the change in NDCG when the two documents swap, as [Training objective](training-objective.md#how-lambdamart-weights-a-pair) explains. For documents $`i`$ and $`j`$ in the same query, that weight is:

```math
w_{ij} = \frac{\lvert (g_i - g_j)(d_i - d_j) \rvert}{\mathrm{IDCG}}
```

- $`g_i`$ is the gain of document $`i`$, which is its label.
- $`d_i = 1 / \log_2(r_i + 1)`$ is the discount of document $`i`$, where $`r_i`$ is its rank, starting at 1.
- $`\mathrm{IDCG}`$ is the DCG of the best order of the query's documents.

The weight of a pair grows with the gap between the two gains. Take two pairs of one query with the same discount gap. If the label gap of one pair is 10 times the label gap of the other, its weight is 10 times as large.

`sqrt` shrinks the gaps between high labels more than the gaps between low labels. Take a made-up query with 50 documents in the best order:

| Group | Documents | `raw_label` | `sqrt` label |
|---|---|---|---|
| Bought | 1 | 3.0 | 1.7321 |
| Viewed | 9 | 1.0 | 1.0 |
| Seen and skipped | 40 | 0.8 | 0.8944 |

The top gap is bought minus viewed. The bottom gap is viewed minus seen and skipped. With `raw_label`, the top gap is 2.0 ÷ 0.2 = 10 times the bottom gap. With `sqrt`, it is 0.7321 ÷ 0.1056 = 6.9 times the bottom gap.

The 50 documents make 409 pairs with different labels. The table puts the pairs into groups by the two documents in each pair. It gives each group's share of the total pair weight, from the formula above.

| Pair group | Pairs | Share with `raw_label` | Share with `sqrt` |
|---|---|---|---|
| Bought and viewed | 1 × 9 = 9 | 11.6% | 10.6% |
| Bought and seen and skipped | 1 × 40 = 40 | 74.2% | 70.6% |
| All pairs with the bought document | 9 + 40 = 49 | 85.8% | 81.3% |
| Viewed and seen and skipped | 9 × 40 = 360 | 14.2% | 18.7% |
| All pairs | 49 + 360 = 409 | 100% | 100% |

So with `sqrt`, the 360 pairs of a viewed document and a seen and skipped document get more of the weight. Their share grows from 14.2% to 18.7%.

## Per-query transformers

The smoothed rate formula in [Calculating the smoothed rate of a document](#calculating-the-smoothed-rate-of-a-document) adds `nu` made-up impressions at the prior's rate to each document. When `nu` is large relative to a document's `impression_count`, there are many more made-up impressions than real ones. So the document's rate stays close to the target's prior. Documents with few impressions then get nearly the same rates, and so nearly the same `raw_label`. Take a made-up dataset with one query of four documents and the shipped `conversion_rate_targets`. Each document was seen in 10 sessions:

| Document | `view_count` | `add_to_cart_count` | `purchase_count` | `raw_label` | `PerQueryMinMaxLabelTransformer` label |
|---|---|---|---|---|---|
| A | 5 | 2 | 1 | 0.5326 | 1.0 |
| B | 3 | 1 | 0 | 0.4624 | 0.4925 |
| C | 1 | 0 | 0 | 0.4108 | 0.1204 |
| D | 0 | 0 | 0 | 0.3942 | 0.0 |

Every raw label is at least 0.3942. That shared amount adds to the DCG of every order, so even the worst order gets an NDCG close to 1. With their defaults, both per-query transformers give each query's lowest document a label of 0. The table scores the worst order, D, C, B, A, with `ndcg_exp_gain: false`:

| Gain | D | C | B | A | NDCG of D, C, B, A |
|---|---|---|---|---|---|
| `raw_label` | 0.3942 | 0.4108 | 0.4624 | 0.5326 | 0.9287 |
| `PerQueryMinMaxLabelTransformer` label | 0.0 | 0.1204 | 0.4925 | 1.0 | 0.5492 |

Both per-query transformers fit each `qid` on its own. So a label can only be compared with labels of the same query. Within a query, a higher raw label never gets a lower label.

`PerQueryMinMaxLabelTransformer` writes this label for each document:

```math
y = l + (h - l) \frac{x - x_{\min}}{x_{\max} - x_{\min}}
```

- $`y`$ is the label of the document.
- $`x`$ is the `raw_label` of the document.
- $`x_{\min}`$ and $`x_{\max}`$ are the lowest and highest `raw_label` of the query.
- $`l`$ and $`h`$ are `low` and `high` from the `range: [low, high]` setting. The default is `[0, 1]`.

A query whose raw labels are all equal gets `low` for every document. Use it when you want to keep the ratios between a query's label gaps. Its labels are fractions, so it needs `ndcg_exp_gain: false`.

`PerQueryKMeansLabelTransformer` sorts each query's raw labels into `groups` clusters with one-dimensional k-means, the same way scikit-learn 1.7's [`KBinsDiscretizer(strategy="kmeans")`](https://scikit-learn.org/1.7/modules/generated/sklearn.preprocessing.KBinsDiscretizer.html) does. The lowest group gets 0 plus `offset`. `groups` defaults to `5` and `offset` to `0`. Equal raw labels get equal labels, and a query can get fewer than `groups` grades. Use it when you want whole-number grades, or when you want to try `ndcg_exp_gain: true`.

```yaml
label_transformer:
  class: "Ltr::DatasetAggregation::PerQueryKMeansLabelTransformer"
  groups: 5
  offset: 0
```

## Write your own

A label transformer is a class. The pipeline calls `Transformer.call(aggregated_data, config:)` once, after the label step, with every labelled row. `config` is the config object of the run. The base class keeps both arguments and reads them with the private methods `aggregated_data` and `config`. A subclass that defines `initialize` must take the same two arguments and call `super`. To write one, subclass `Ltr::DatasetAggregation::LabelTransformer` and define the private method `transform(aggregated_data)`.

`aggregated_data` is an `Ltr::Data::RowStore` with one row per query and document. Its `:raw_label` column holds the raw labels. `transform` writes a `:label` column and returns the `RowStore`. This example sets each label to $`\ln(1 + \text{raw\_label})`$:

```ruby
class MyApp::Ltr::MyLabelTransformer < Ltr::DatasetAggregation::LabelTransformer
  private

    def transform(aggregated_data)
      raw_labels = pluck_column(aggregated_data, :raw_label)
      set_labels(aggregated_data, raw_labels.map { |raw_label| Math.log(1 + raw_label) })
    end
end
```

`pluck_column(data, key)` returns one column as an array. `set_labels(data, labels)` writes the `:label` column and returns the `RowStore`, so it can be the last line of `transform`.

Name the class in config:

```yaml
label_transformer:
  class: "MyApp::Ltr::MyLabelTransformer"
```

Before `transform` runs, the base class raises `ArgumentError` if `aggregated_data` is not a `RowStore` or has no `:raw_label` column. An empty `RowStore` with a `:raw_label` column is accepted. The pipeline never passes one, because `DatasetFinalizer` raises `Ltr::InvalidDatasetError` first when aggregation gives no rows. With `cascade_cutoff: false`, the gem appends the negatives with a label of 0 after your class runs. So treat 0 as the lowest label.

### Write a per-query transformer

To fit each query on its own, subclass `Ltr::DatasetAggregation::PerQueryLabelTransformer` instead. It groups the rows by `:qid` and calls the private method `query_labels(values)` once per query. `values` holds the query's raw labels as floats. `query_labels` returns one label per value, in the same order. The base class writes the `:label` column. It raises `ArgumentError` if the `RowStore` has no `:qid` column.

This example subtracts the query's lowest raw label from each raw label, then raises the result to the power `power`:

```ruby
class MyApp::Ltr::MyPerQueryLabelTransformer < Ltr::DatasetAggregation::PerQueryLabelTransformer
  def self.settings_from(label_transformer)
    { power: setting(label_transformer, "power", 1, "a number above 0") { |value| value.is_a?(Numeric) && value > 0 } }
  end

  private

    def query_labels(values)
      lowest = values.min
      values.map { |value| (value - lowest)**settings[:power] }
    end
end
```

`self.settings_from(label_transformer)` is optional. It gets the `label_transformer` section of the config as a hash and returns your settings. The default returns `{}`. `query_labels` reads the result from `settings`. The private class method `setting(label_transformer, key, default, requirement)` reads one key. It raises `Ltr::ConfigurationError` when the block returns false. `ConfigValidator` also calls `settings_from` when the config loads, so a bad value fails before the dataset is built.

```yaml
label_transformer:
  class: "MyApp::Ltr::MyPerQueryLabelTransformer"
  power: 2
```

A class outside the `Ltr::DatasetAggregation::` namespace can add any key under `label_transformer`. The config load gives no unknown-key warning for these keys.
