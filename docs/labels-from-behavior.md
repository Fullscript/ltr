# Labels from behavior

This page explains how the gem uses user events to calculate a training label for each query group and document. It shows how to inspect the counts behind a label and how to keep documents that were not examined.

## Glossary

| Term | Meaning |
|---|---|
| Cascade | The rule that decides which documents a user examined in a session. Every document at or above the deepest position with a cascade action is examined. The documents below it are dropped unless `dataset_builder.cascade_cutoff` is `false`. |
| Cascade action | A configured action other than `impression`. The loaders read only the events of cascade actions, and the cascade cutoff uses only them. |
| Conversion-rate target | One entry in `dataset_builder.conversion_rate_targets`. It defines a rate, `numerator / denominator`, with a `weight` and a smoothing strength `nu`. |
| Impression | One session in which the cascade marks a document as examined. A document gets at most one impression per session. |
| `label` | The target value for training the model. |
| Negative | A document with 0 impressions in every session of its query group. It is kept only when `dataset_builder.cascade_cutoff` is `false`. Its `raw_label` and `label` are 0. |
| Query group | All rows that share a `qid`. A group holds the candidate documents for one `user_query` and one value of each `dataset_builder.additional_qid_fields` field. XGBoost builds pairs only inside a group. |
| `raw_label` | The sum of `weight × smoothed rate` over the conversion-rate targets. It is the label before any transformer. |
| Session | One search by one user, which is one record in the queries index. The docs also call it a query record. |

[UBI documents](ubi-documents.md#which-documents-the-pipeline-reads) explains which searches and events the pipeline reads.

## Cascade impressions

The table shows how the gem counts actions and impressions for a session. A cascade action is an action named as a numerator or denominator in `dataset_builder.conversion_rate_targets`, except `impression`.

| Case | Result |
|---|---|
| A document is at or above the deepest position with a cascade action | The document gets one impression. |
| A document is below the deepest position with a cascade action | The document is dropped when `dataset_builder.cascade_cutoff` is `true`, the default. Set it to `false` to keep the document with 0 impressions. |
| A session has no cascade action on a ranked and scored document | The session contributes no rows or counts to the modelling dataset. |
| An action occurs more than once on a document in one session | The action counts once for that document. |

The position comes from `dataset_builder.hit_ids_field`, which defaults to `query_response_hit_ids`. A document also needs a non-empty score object to become a row. See [UBI documents](ubi-documents.md#query-documents) for the fields to log. The gem sums the action and impression counts over the sessions of each query group and document.

## Conversion-rate targets

Each entry in `dataset_builder.conversion_rate_targets` gives a count for the numerator and a count for the denominator. The denominator defaults to `impression_count`. The smoothing strength `nu` sets how many observations the overall rate is worth. A larger `nu` keeps a document's rate closer to the overall rate. The example config has these targets:

| Target | Numerator | Denominator | Weight | Smoothing strength (`nu`) |
|---|---|---|---|---|
| View rate (`ctr`) | `view_count` | `impression_count` | 1 | 50 |
| Add-to-cart rate (`atcr`) | `add_to_cart_count` | `impression_count` | 2 | 100 |
| Purchase rate (`cvr`) | `purchase_count` | `impression_count` | 3 | 150 |

The gem smooths each rate using the counts of all examined rows. It multiplies each smoothed rate by its `weight` and sums the results to get `raw_label`. [Label transformers](label-transformers.md#calculating-the-smoothed-rate-of-a-document) gives the formula. [Config](config.md#dataset_builderconversion_rate_targets) lists the target settings and their rules.

A numerator above its denominator raises `ArgumentError`. Set `dataset_builder.conversion_rate_targets[].allow_invariant_violation: true` to keep such rows and log a warning. The default is `false`.

The gem then applies `label_transformer.class` to get `label`. The example config uses `Ltr::DatasetAggregation::SqrtLabelTransformer`. If the class is unset or blank, the gem copies `raw_label` to `label`. [Label transformers](label-transformers.md#built-in-transformers) lists the choices.

### Example labels

This example uses made-up searches and events for `magnesium` and `vitamin c`. Each query has 80 sessions and the same three documents in the same order. It uses the targets in the table above and the `Ltr::DatasetAggregation::SqrtLabelTransformer` label transformer. The counts are per query group and document. The labels are rounded to 4 decimal places.

| Query | Document | Impressions | Views | Add-to-carts | Purchases | `raw_label` | `label` |
|---|---|---|---|---|---|---|---|
| `magnesium` | `prodA` | 70 | 70 | 48 | 35 | 3.2768 | 1.8102 |
| `magnesium` | `prodB` | 55 | 55 | 24 | 12 | 2.8245 | 1.6806 |
| `magnesium` | `prodC` | 35 | 35 | 9 | 3 | 2.6921 | 1.6408 |
| `vitamin c` | `prodA` | 70 | 70 | 48 | 35 | 3.2768 | 1.8102 |
| `vitamin c` | `prodB` | 55 | 55 | 24 | 12 | 2.8245 | 1.6806 |
| `vitamin c` | `prodC` | 35 | 35 | 9 | 3 | 2.6921 | 1.6408 |

## Negatives

Set `dataset_builder.cascade_cutoff: false` to keep documents below the cutoff. A document can be below the cutoff in one session and examined in another. Its counts are summed across the query group, so it is a negative only when its total `impression_count` is 0. The gem gives each negative a `raw_label` and `label` of 0. Negatives do not contribute to the smoothed rates or enter the label transformer.

The table shows how to limit negatives in each query group. The made-up example has 3 examined documents and 10 negatives.

| Setting | Result | Example |
|---|---|---|
| `dataset_builder.negative_downsample_ratio` is unset | The gem keeps all negatives. | The gem keeps all 10 negatives. |
| `dataset_builder.negative_downsample_ratio` is a positive number | The gem keeps at most the number of examined documents times the ratio, rounded up to a whole number of documents. The setting requires `dataset_builder.cascade_cutoff: false`. | A ratio of 1.5 keeps 5 negatives: $`\lceil 3 \times 1.5 \rceil = 5`$. |

The kept negatives count toward `dataset_builder.min_documents_per_query`, which defaults to 3 documents. Query groups with fewer documents are dropped.

## Check a label with `debug_mode`

Set `dataset_builder.debug_mode: true` to inspect counts. The default is `false`. Do not train on the resulting dataset. [Modelling dataset CSV](dataset-csv.md#other-columns-the-pipeline-writes) explains its columns.
