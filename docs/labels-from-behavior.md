# Labels from behavior

This page explains how the gem builds the label of each query and document from user events. It covers which documents count as examined, how the rates in `dataset_builder.conversion_rate_targets` add up to `raw_label`, how smoothing treats a document with few impressions, how unexamined documents become negatives, and how to check a label with `debug_mode`. [Label transformers](label-transformers.md) explains how `raw_label` becomes the `label` the model trains on.

## The input

The gem learns only from implicit feedback. It reads [User Behavior Insights](https://github.com/o19s/ubi) (UBI) data from two [OpenSearch UBI](https://docs.opensearch.org/latest/search-plugins/ubi/index/) indexes. The queries index holds each search and the documents it returned. The events index holds actions such as a view, an add to cart or a purchase.

[UBI documents](ubi-documents.md#which-documents-the-pipeline-reads) gives the index names, the date window and the event count. A search with no events in that window is not in the dataset.

## From events to a label

A session is one search, which is one record in the queries index. The dataset builder runs these steps:

1. `UbiJoiner` joins each event to its session. It drops a search with a blank `user_query` and trims and lowercases the rest.
2. `QueryAggregator` makes one row for each document in a session and counts its actions, using the cascade rule below.
3. `UserQueryAggregator` sums the `_count` columns over the sessions of each `qid` and document. [Query groups](learning-to-rank.md#query-groups-qid) explains which sessions share a `qid`.
4. `NegativeDownsampler` drops some [negatives](#negatives) when `negative_downsample_ratio` is set.
5. `LabelCreator` computes `raw_label` from the counts.
6. A [label transformer](label-transformers.md) turns `raw_label` into `label`.
7. `DatasetFilters` removes queries with fewer than `min_documents_per_query` documents (shipped `3`).

The `sqlite` engine runs steps 1 to 4 in SQL. It gives the same results as the `ruby` engine. See [What both engines give](aggregation-engines.md#what-both-engines-give).

### Cascade impressions

A user who viewed the 3rd result probably looked at results 1 and 2. Counting every returned document as an impression would give low labels to documents that were never on screen.

So in each session, the gem finds the deepest position that had a cascade action. A cascade action is a numerator or a denominator in `conversion_rate_targets`, other than `impression`. Every document at or above that position gets one impression. The documents below it were not examined, and the gem drops them unless `cascade_cutoff` is `false`. A session with no cascade action adds no rows.

A document's position is its place in `dataset_builder.hit_ids_field` (shipped `query_response_hit_ids`). A document with no entry in the session's [`scores`](ubi-documents.md#query-documents) gets no row.

Each action count is capped at 1 per document per session. So `view_count` counts sessions with a view, and a numerator never exceeds `impression_count`.

Example (made-up session). The search "magnesium" shows five products. The user views Magnesium citrate and buys Magnesium threonate, so the cutoff is position 4.

| Position | Product | `impression_count` | `view_count` | `purchase_count` |
|---|---|---|---|---|
| 1 | Magnesium glycinate | 1 | 0 | 0 |
| 2 | Magnesium citrate | 1 | 1 | 0 |
| 3 | Magnesium oxide | 1 | 0 | 0 |
| 4 | Magnesium threonate | 1 | 0 | 1 |
| 5 | Magnesium malate | dropped | | |

### Conversion-rate targets

Each entry in `conversion_rate_targets` defines one rate, `numerator / denominator`, over the summed counts. The shipped entries are:

| `name` | `numerator` | `denominator` | `weight` | `nu` |
|---|---|---|---|---|
| `ctr` | `view_count` | `impression_count` | 1 | 50 |
| `atcr` | `add_to_cart_count` | `impression_count` | 2 | 100 |
| `cvr` | `purchase_count` | `impression_count` | 3 | 150 |

`denominator` defaults to `impression_count`. `raw_label` is the sum of `weight × smoothed rate` over the entries.

`LabelCreator` raises `ArgumentError` when a numerator is greater than its denominator. The message names the first such `qid` and document. The per-session cap rules this out for the default denominator. For a custom denominator such as `view_count`, `allow_invariant_violation: true` on the entry logs a warning instead.

### Smoothing the rates

One impression and one view give a view rate of 1.0. So `LabelCreator` adds `nu` made-up impressions at the dataset's average rate `mu` to every row:

```
mu            = sum of the numerators / sum of the denominators   (all rows)
smoothed_rate = (numerator + mu × nu) / (denominator + nu)
```

A product with few impressions, such as one that rarely ranked high, keeps a rate near `mu`. A product with many impressions keeps a rate near its own. A bigger `nu` keeps rates nearer to `mu`. `nu` must be greater than 0.

Example (made-up counts). Take the `ctr` entry only (`nu` 50) and a dataset of three products. Then `mu = 8 / 22 = 0.3636` and `mu × nu = 18.18`.

| Product | `impression_count` | `view_count` | Raw rate | Smoothed `ctr` |
|---|---|---|---|---|
| Magnesium glycinate | 10 | 5 | 0.5 | 0.3864 |
| Magnesium citrate | 10 | 1 | 0.1 | 0.3197 |
| Magnesium oxide | 2 | 2 | 1.0 | 0.3881 |

For Magnesium oxide, `(2 + 18.18) / (2 + 50) = 0.3881`. Its raw rate is twice Magnesium glycinate's, but its smoothed rate is only 0.0017 higher. The smoothed rates sit in a narrow band, from 0.32 to 0.39. [Per-query transformers](label-transformers.md#per-query-transformers) explains why that matters for NDCG.

A smoothed rate is above 0 whenever its action occurs anywhere in the dataset, because `mu` is then above 0. So with the shipped targets, an examined document's `raw_label` is above 0 even when nobody acted on it. The gem has no filter for low labels.

### Negatives

With `dataset_builder.cascade_cutoff: false`, the documents below the cutoff stay with `impression_count` 0. A document with 0 impressions in every session of its query is a negative. Keeping the negatives makes the aggregation tables about 6 times larger on a production pull.

Negatives skip `LabelCreator`. Smoothing would give a negative a rate of exactly `mu`, which is above the rate of a document that was seen and skipped. So the gem labels the examined documents alone, then appends the negatives with `raw_label` and `label` of 0. The examined documents get the labels of a run with the cutoff on. The negatives count toward `min_documents_per_query`.

`dataset_builder.negative_downsample_ratio` caps the negatives in each query at `ceil(ratio × examined documents)`. The gem keeps the negatives with the lowest hash rank. The rank hashes the top-level `seed` (shipped `1967`), the query's group key and the doc ID. Both engines compute the same rank, so they keep the same negatives. Setting the ratio while `cascade_cutoff` is on raises `Ltr::ConfigurationError` when the config loads.

## Check a label with `debug_mode`

After labelling, `BehaviouralFeatureBuilder` replaces each `_count` column with the document's total across the train-split queries only, because inference serves that total as a feature. A document with no train rows is the exception. The feature store gets its totals over the val and test rows instead, saved under `fallback_feature_totals` in the serving file. The CSV does not hold them. The gem then drops `impression_count`. So a normal dataset does not hold the counts the label used.

`dataset_builder.debug_mode: true` skips `BehaviouralFeatureBuilder`. The `_count` columns and `impression_count` then stay at the `qid` and document level, so you can recompute `raw_label` from the rows. Never train on a `debug_mode` dataset. Its `_count` columns differ from what inference serves, and its `conversion_features` columns are missing. Training does not stop on a missing feature, so the gem logs a warning instead.
