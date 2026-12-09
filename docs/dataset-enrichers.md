# Dataset enrichers

This page explains how a host app adds its own document features to a dataset for model training.

## Glossary

| Term | Meaning |
|---|---|
| Feature | A named number that describes one candidate, such as `bm25_name` or `purchase_count`. For each candidate, the model reads one value for each feature it uses. |
| Feature-store feature | A value that describes the document for every query, such as `purchase_count`. `feature_store.features` lists them. Inference takes the value from the request fields, or from the feature store when the request has none. |
| Host app | The app that runs the search in OpenSearch, logs it to UBI and calls the gem to rerank the results. |
| One-hot column | A `<column>_<value>` column that `ltr:aggregate` makes from a text column, such as `query_type_brand`. It holds 1 for that value and 0 for any other. |

The full list is in the [glossary](glossary.md).

## Example dataset

This example uses made-up supplement products and queries. The enricher returns these features for each product:

| `doc_id` | `review_count` | `average_rating` | `form` |
|---|---|---|---|
| prodA | 42 | 4.7 | capsule |
| prodB | 30 | 4.3 | softgel |
| prodC | 18 | 4.1 | capsule |

The gem joins the features to the modelling dataset on `doc_id` and turns `form` into one-hot columns. The table shows selected columns from the joined dataset. The `label` values are rounded to 3 decimal places.

| `qid` | `user_query` | `doc_id` | `bm25_name` | `label` | `split` | `review_count` | `average_rating` | `form_capsule` | `form_softgel` |
|---|---|---|---|---|---|---|---|---|---|
| 1 | magnesium | prodA | 0.9 | 1.810 | train | 42.0 | 4.7 | 1 | 0 |
| 1 | magnesium | prodB | 0.6 | 1.681 | train | 30.0 | 4.3 | 0 | 1 |
| 1 | magnesium | prodC | 0.3 | 1.641 | train | 18.0 | 4.1 | 1 | 0 |
| 2 | vitamin c | prodA | 0.8 | 1.810 | test | 42.0 | 4.7 | 1 | 0 |
| 2 | vitamin c | prodB | 0.5 | 1.681 | test | 30.0 | 4.3 | 0 | 1 |
| 2 | vitamin c | prodC | 0.2 | 1.641 | test | 18.0 | 4.1 | 1 | 0 |

## Write an enricher

Subclass `Ltr::DatasetAggregation::DatasetEnricher` in the host app and implement `fetch_features`. The method receives the dataset's unique document ids as strings. Return a `Rover::DataFrame` with one column for the ids and one column for each feature. Set `dataset_builder.doc_id_field` to the id column name, which defaults to `doc_id`.

The example below calls a host-app method named `load_features_for`. Replace that method with your own lookup.

```ruby
module MyApp
  module Ltr
    class DatasetEnricher < ::Ltr::DatasetAggregation::DatasetEnricher
      def fetch_features(unique_doc_ids)
        Rover::DataFrame.new(load_features_for(unique_doc_ids))
      end
    end
  end
end
```

Set `dataset_enricher.class` to the class name. It has no default, so leave it blank to run without an enricher.

```yaml
dataset_enricher:
  class: "MyApp::Ltr::DatasetEnricher"
```

A subclass that overrides `initialize` must accept `config:`.

## Join the features

`ltr:aggregate` joins the returned features to the dataset by `dataset_builder.doc_id_field`. The table shows what to return and how the join handles common cases.

| Returned data | Result |
|---|---|
| Document ids as `Integer` or `String` | The gem converts them to strings for the join. A `nil` id is skipped. The gem raises `ArgumentError` for any other type. Cast those ids to `Integer` or `String`. |
| More than one row for a document id | The gem keeps the first row and logs a warning. |
| A feature column with the name of a dataset column | The gem raises `ArgumentError`. Give the feature a new name. |
| A frame with no rows | The dataset is unchanged. |
| A frame with rows but no ids that match the dataset | The gem raises `Ltr::InvalidDatasetError`. Check the ids and the host data. |
| No feature row for a dataset document | The document's rows stay in the dataset. Numeric features are missing and one-hot columns are `0`. |

Numeric feature values become floats. A `nil`, blank string or `NaN` value is missing. The gem treats the string `"NaN"` as missing too. If any value in a column is a string, such as `"capsule"`, the gem treats the whole column as text. This is true even when other values in the column are numbers. A blank string or `"NaN"` does not count, because the gem treats those as missing. The gem turns every other value in that column into a string, so `5` becomes `"5"`.

## Use text features

`ltr:aggregate` replaces an enricher's text column with one one-hot column for each distinct value. For example, a made-up `brand` column with `acme` and `zeta` gives `brand_acme` and `brand_zeta`. A missing value gives `0` in every one-hot column. See [One-hot columns](features.md#one-hot-columns) for how inference uses them.

The table shows the checks on text values after the join.

| Text values | Result |
|---|---|
| 10 to 99 distinct values | The gem logs a warning. |
| 100 or more distinct values | The gem raises `ArgumentError`. Drop the column or group its values into fewer categories. |
| A one-hot column name that matches an existing column or another one-hot column | The gem raises `ArgumentError`. Change the feature names or values. |
| A feature name containing `[`, `]` or `<` | Training and optimization raise `ArgumentError` when they use the feature. Change the feature name or text value. |

`feature_transformations` does not apply to enricher columns. See [Feature transforms](features.md#feature-transforms).

## Train on the new columns

Add the new feature names to `feature_store.features` or `search_time_features`. For a text feature, list the one-hot column names rather than the source column. The available names depend on the values in the dataset. See [Which features the model reads](features.md#which-features-the-model-reads) for the training feature list and the effect of `optimized_features` and `ssm.enabled`.

To include the features in optimization, add their names to `optimization.feature_store_features` or `optimization.search_time_features` and run `ltr:optimize`. See [Feature selection](optimization.md#feature-selection).
