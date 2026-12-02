# Dataset enrichers

An enricher joins host-app features into the dataset after it is built. The pipeline picks the class by name from config. You do not change the gem.

Subclass `Ltr::DatasetAggregation::DatasetEnricher` and implement `fetch_features`. It receives the unique doc ids of the dataset, as they are in the dataset. It returns a `Rover::DataFrame` with a column named `dataset_builder.doc_id_field` and one column per feature:

```ruby
module Search
  module Ltr
    class DatasetEnricher < ::Ltr::DatasetAggregation::DatasetEnricher
      def fetch_features(unique_doc_ids)
        Rover::DataFrame.new(load_features_for(unique_doc_ids))
      end
    end
  end
end
```

Then name the class in config. The pipeline resolves it at run time:

```yaml
dataset_enricher:
  class: "MyApp::Ltr::DatasetEnricher"
```

## Rules the pipeline applies

- The id column is `dataset_builder.doc_id_field`. The dataset must have it, or the enricher raises `ArgumentError`. Your frame must have a column with the same name.
- Doc ids are strings. Your frame may hold `Integer` or `String` ids, and the enricher turns both into strings before the join, so `12` joins as `"12"`. A `nil` id is skipped. Any other id type raises `ArgumentError` that names the column and the type, and says to cast the ids to `Integer` or `String`. A `Float` raises too, because Rover turns an integer column with a `nil` into `Float`, and `12` would become `"12.0"`.
- A doc id that appears in more than one row of your frame keeps its first row. The enricher logs a warning with the duplicate count and a few example ids. Without this the join would repeat dataset rows.
- A row with no doc id (`nil` or `NaN`) is left out of the ids your subclass gets. The row stays in the dataset with `NaN` in the new columns, and its id stays empty.
- Every column in your frame must be new to the dataset, apart from the join column (`dataset_builder.doc_id_field`). If one is not, the enricher raises `ArgumentError` naming the columns, before it changes the dataset.
- A column of numbers becomes floats. A missing value (`nil`) is always `NaN`, in float and object columns alike. `NaN` means the value is missing. It is not a zero.
- A blank string and the text `NaN` count as missing. In a column of numbers they become `NaN`, so `[1.5, "NaN"]` and `[1.5, ""]` give `[1.5, NaN]` with no warning.
- A column is text when at least one value that is not `nil`, a `Float` `NaN`, blank or the text `NaN` is a `String`. A text column is one-hot encoded. See [Text columns](#text-columns). A column of only blank and `NaN` strings becomes blank strings. It has no flags, and the pipeline drops it.
- A column that mixes strings with numbers, such as `["acme", 1.5]`, is text. Each value that is not missing goes through `to_s`, so the flags are `<column>_acme` and `<column>_1.5`. An `Integer` `2` gives `"2"` and a `Float` `1.0` gives `"1.0"`.
- The subclass gets only the doc ids. The pipeline passes its own config to the enricher, as `Ltr::DatasetAggregation::DatasetEnricher.call(dataset, config:)`. The enricher reads `doc_id_field` from that config. A subclass that overrides `initialize` must accept `config:`.
- Doc ids are strings from both aggregation engines. Your subclass gets them as strings, so a lookup keyed by `Integer` ids needs a cast inside `fetch_features`. The frame you return does not need one.
- When your frame has no rows, the enricher returns the dataset unchanged and logs at `info`. An empty frame can be intended, so it does not warn or raise. The same happens when the dataset has no doc ids at all.
- When your frame has rows and none of their ids is in the dataset, the enricher raises `Ltr::InvalidDatasetError`. This usually means the host has no rows for the dataset ids.
- When some ids match, the enricher logs how many of the dataset ids matched.
- The join is a left join on `dataset_builder.doc_id_field`. Rows with no match get `NaN` in the new float columns, and 0 in every flag of a text column.

## Text columns

The pipeline one-hot encodes each text column after the join. It replaces the column with one `<column>_<value>` column of 1 and 0 per distinct value. `brand` with the values `acme` and `zeta` becomes `brand_acme` and `brand_zeta`. A string column of numbers is encoded too, so `["1.5", "2"]` gives `size_1.5` and `size_2`.

- A row with no match, a row with no doc id, and a `nil`, blank or `NaN` value get 0 in every flag. There is no `<column>_NaN` flag.
- Only the columns your enricher added are encoded. The dataset columns, such as `split`, stay as they are.
- The flag names are saved with the one-hot column names in the `.serving.json` file. Serving gives a flag that the request and the feature store leave out the value 0.
- A value that training never saw has no flag. All the known flags are 0 for it.
- The pipeline raises `ArgumentError` when a flag has the name of a column in the dataset, or when two columns give the same flag name.
- The pipeline logs at `info` how many flags each text column becomes. It logs a warning when a column has 10 or more distinct values, and raises `ArgumentError` when it has 100 or more. A blank or `NaN` value is not counted. The error names the column and the count. Drop the column or bucket its values into fewer categories. Both numbers are `WARN_DISTINCT_VALUES` and `MAX_DISTINCT_VALUES` on `Ltr::Features::EnrichedColumnEncoder`.
- `ltr:train` and `ltr:optimize` raise `ArgumentError` naming a feature whose name has `[`, `]` or `<`, because XGBoost rejects it. A text value with one of these characters gives such a flag. Aggregate does not check.
- `feature_transformations` do not apply to these flags.
- The flag names depend on the data. List the flags, such as `brand_acme`, in `feature_store.features`, not the source column `brand`. Listing `brand` fails at deploy, because the CSV has no `brand` column. If a value disappears from the data, its flag disappears on the next `ltr:aggregate`, and a deploy that lists it fails.

## Train on the new columns

Joining a column does not train on it. Add its name (for a text column, the `<column>_<value>` flag names) to [`search_time_features`](config.md#search_time_features) or [`feature_store.features`](config.md#feature_store). The model uses only the features that those lists name. After `ltr:optimize` has written `optimized_features`, the model uses that list instead. Re-run `ltr:optimize` to pick up the new column.

See [Config](config.md#dataset_enricher) for the key. `DatasetEnricher#fetch_features` is part of the [public API](public-api.md).
