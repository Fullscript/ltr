# Features

The model scores each candidate document from a list of numbers that describe it. Each of those numbers is a feature. This page explains the two kinds of feature the gem supports. For each kind, it shows where the training data gets the value, where a live search gets it, and what the host app has to send. It also explains how training picks the features the model reads. The page assumes you have read [Learning to rank](learning-to-rank.md).

## Glossary

| Term | Meaning |
|---|---|
| Candidate | One document that OpenSearch returned for a search. The model gives each candidate a `score`. |
| Feature | A named number that describes one candidate, such as `bm25_name` or `purchase_count`. For each candidate, the model reads one value for each feature it uses. |
| Feature list | The names of the features the model reads, in order. Training picks the list and saves it in the model file. |
| Feature store | A table of feature-store values that deploy ships with the model when `feature_store.include_in_deployment` is `true`. Inference looks up a value in it by feature name and doc id, only when the request fields have no value for that feature. |
| Host app | The app that runs the search in OpenSearch, logs it to UBI and calls the gem to rerank the results. |
| Local reranker | `Ltr::Inference::LocalReranker`, the inference backend that scores candidates inside the host app's own process. It loads the model file from `deploy.local_path` by default. |
| Modelling CSV | The gzipped CSV that `ltr:aggregate` writes to `training.modelling_dataset_path` with `.gz` added. It has one row for each document in each query group, and a column for each feature. |
| Request fields | The `fields` list of `{ "name": ..., "value": ... }` pairs that the host app sends with each candidate when it asks the model to rerank. Inference uses a value from them before it looks in the feature store. |
| SageMaker endpoint | The AWS SageMaker endpoint that the SageMaker deploy creates, named `<model.name>-endpoint`. `Ltr::Inference::SagemakerClient` sends it the payload and gets the scores back. |
| UBI | User Behavior Insights, the query and event logs that the host app writes to OpenSearch. The shipped index names are `ubi_queries` and `ubi_events`. |

## Two kinds of feature

A search-time feature describes how well a document matches one query, so its value changes from query to query. A feature-store feature describes the document itself, such as how often users bought it, so it has the same value for every query.

| | Search-time feature | Feature-store feature |
|---|---|---|
| Describes | How well the document matches the query | The document, for every query |
| Examples | `bm25_name`, `relevancy`, `bm25_name_rank` | `view_count`, `purchase_count`, `purchase_conversion` |
| Training value comes from | The scores the host app logged in UBI | UBI events in the train split, or a dataset enricher |
| Live value comes from | The request fields | The request fields, else the feature store |
| Config key | `search_time_features` | `feature_store.features` |

## Search-time features

The search engine computes a search-time feature while it runs the search, such as the BM25 score of the product name. The host app uses each score twice, as the diagram shows.

```mermaid
---
config:
  flowchart:
    wrappingWidth: 480
---
flowchart LR
    S["Host app runs a search,<br>OpenSearch scores each candidate"] -->|"logs the scores"| Q[("UBI query record<br>query_attributes.scores")]
    Q -->|"ltr:aggregate"| CSV[("Modelling CSV<br>one column per score")]
    CSV -->|"ltr:train"| M["Model"]
    S -->|"puts the same scores in"| R["Request fields for each candidate<br>in the host app's rerank request"]
    R -->|"sent to the model"| M

    classDef default fill:#f7f7f7,stroke:#525b66,stroke-width:1.5px,color:#1f2937
    classDef external fill:#cbd2d9,stroke:#465462,stroke-width:1.5px,color:#17212b
    class S external
```

For training, the host logs the scores on the UBI query record, under `query_attributes.scores`, keyed by doc id. The dataset pipeline copies each score into a CSV column of the same name, except a score whose name the gem reserves (see [Reserved score names](ubi-documents.md#reserved-score-names)). When the same query and document appear in several sessions, the row keeps the scores from the newest session that examined the document.

At a live search, the host app sends the model the same scores that OpenSearch produced. It puts them in the request fields of each candidate. Two rules keep the scores the same as in training:

- Use the same name that the score has in UBI.
- Send the value exactly as the host logged it. Do not transform it. The model applies the [feature transforms](#feature-transforms) itself.

Each score must come from the same scoring in both places. If it comes from a different scoring, the model sees different numbers at inference from the ones it trained on.

List the scores the model uses in `search_time_features`:

```yaml
search_time_features:
  - relevancy
  - bm25_name
  - bm25_description
```

The modelling CSV also has three columns that the gem computes itself: `original_position`, `query_length_tokens` and `bm25_fields_matched`. [Modelling dataset CSV](dataset-csv.md#other-columns-the-pipeline-writes) defines them. The model uses them only if you list them in `search_time_features`. Neither inference backend computes them, so the host must send them in the request fields like any other search-time feature. A UBI score cannot use these names, so the dataset always holds the gem's value for them.

## Rank and relative score

A raw BM25 score depends on the query, so a score of 9 can be high for one query and low for another. `feature_engineering` adds two search-time features that compare a document's score with the scores of the other candidates in the same search request:

```yaml
feature_engineering:
  - rank
  - relative_score
```

- `rank` is the document's position when the candidates are sorted by score, with 1 for the highest. Equal scores share the smaller rank, so the ranks run 1, 2, 2, 4. A score of zero or below gets `-1`. A missing score gets `NaN`, and it does not change the other candidates' ranks. A score is missing when the value is `nil` or `NaN`, or when the candidate has no such field.
- `relative_score` is the score divided by the highest score in the request, rounded to 3 decimal places. Training and the local reranker compute it in Ruby. The SageMaker endpoint computes it in Python. A ratio that is exactly halfway between two 3-place values in decimal, such as `1 / 16` (`0.0625`) or `3 / 400` (`0.0075`), rounds up in Ruby and can round down in Python. On those ratios the endpoint can differ by `0.001`. If the highest score is zero or below, every document with a score gets `0.0`. The highest score is taken over the present scores only. A missing score gets `NaN`.

The table applies both methods to made-up `bm25_name` scores for the query magnesium.

| Product | `bm25_name` | `bm25_name_rank` | `bm25_name_relative_score` |
|---|---|---|---|
| Magnesium glycinate | 12.4 | 1 | 1.0 |
| Magnesium citrate | 9.3 | 2 | 0.75 |
| Magnesium oxide | 9.3 | 2 | 0.75 |
| Zinc | 0.0 | -1 | 0.0 |

For training, the gem builds the configured methods for numeric `relevancy` scores and numeric scores whose name starts with `bm25_`. It excludes `bm25_fields_matched`, reserved names and names that already end in `_rank` or `_relative_score`. Boolean scores count as 1 or 0. Training treats text as categorical, even when it looks like a number. Inference accepts numeric text. Training uses finite numeric scores without clamping them to the float32 range. Inference clamps scores to that range before deriving values. Each generated feature is named `<feature>_<method>`, such as `bm25_name_rank`. The gem adds these names to the feature list, as [Which features the model reads](#which-features-the-model-reads) explains.

For training, the gem computes the values across the scored hit ids in each logged query record before the cascade cutoff and negative downsampling. A repeated hit id contributes once, at its first position. A score for an id outside the hit list does not contribute. When a document appears in several records of a query group, its base and generated values come from the same selected record. An examined record wins over an unexamined record, then the latest timestamp wins. A missing value is not taken from another record. For each enabled method, a generated name takes precedence over a logged score of the same name, even when the generated value is missing.

The SageMaker endpoint and the local reranker compute each `_rank` and `_relative_score` feature in the feature list across the candidates in one inference request. Both values depend on the other candidates in that request. The host sends the base scores, and inference computes the derived values from them.

For `bm25_name_rank`, the base score is `bm25_name`. Send the base score in the request fields for every `_rank` and `_relative_score` feature, even when the base score is not in the feature list. If a candidate has no base score, or sends `null`, its `_rank` and `_relative_score` are `NaN`. This matches the base score, which is `NaN` in training when it is missing. XGBoost treats `NaN` as a missing value. A real score of `0` is not missing. It gets rank `-1` and relative score `0.0`. If no candidate sends the base score, every candidate gets `NaN` for both. In older versions a missing base score counted as `0.0`, so a model trained then should be retrained. Log about as many candidates in UBI for a query as you send for reranking. If the two numbers differ a lot, the same document can get a different rank and relative score at inference from the ones it had in training.

## Feature-store features

A feature-store feature describes a document for every query, such as how often users bought it. The gem computes most of them from UBI events. The diagram shows how `ltr:aggregate` turns the events into columns of the modelling CSV, and how deploy turns those columns into the feature store.

```mermaid
---
config:
  flowchart:
    wrappingWidth: 480
---
flowchart TB
    E[("UBI events<br>such as views and purchases")] --> C["1. Count each action for each query group and document,<br>such as view_count and purchase_count"]
    C --> T["2. For each document, add up its counts from the train rows only,<br>and write that total to every row of the document"]
    T --> R["3. Add the conversion ratios,<br>such as purchase_conversion =<br>purchase_count / view_count"]
    R --> X["4. Apply feature_transformations"]
    X --> CSV[("Modelling CSV")]
    H["Dataset enricher<br>columns from the host app"] --> CSV
    CSV -->|"deploy builds the store"| FS[("Feature store<br>built only when include_in_deployment is true<br>feature name, doc id, value")]

    classDef default fill:#f7f7f7,stroke:#525b66,stroke-width:1.5px,color:#1f2937
    classDef external fill:#cbd2d9,stroke:#465462,stroke-width:1.5px,color:#17212b
    class H external
```

The steps in the diagram work like this:

1. `ltr:aggregate` counts each action, such as a view or a purchase, for each query group and document. These are the `<action>_count` columns.
2. For each document, it adds up each count over the document's rows in the train split. It writes the totals to every row of the document, in all three splits. The val and test actions are left out of the totals, so no val or test action reaches a feature.
3. It adds each ratio in `dataset_builder.conversion_features`, using the train totals. The shipped config defines `cart_conversion` and `purchase_conversion`. A ratio is written only when the document's denominator total is above 0.
4. It applies `feature_transformations`, as [Feature transforms](#feature-transforms) explains.

The table shows made-up counts for one product that appears in three query groups. Two of the groups are in the train split, and one is in the test split.

| `qid` | `split` | `view_count` before step 2 | `purchase_count` before step 2 | `view_count` after | `purchase_count` after | `purchase_conversion` |
|---|---|---|---|---|---|---|
| 1 | train | 4 | 1 | 6 | 1 | 0.167 |
| 3 | train | 2 | 0 | 6 | 1 | 0.167 |
| 6 | test | 3 | 2 | 6 | 1 | 0.167 |

The 3 views and 2 purchases in the test row do not count. Every row gets the same totals, 6 views and 1 purchase, so `purchase_conversion` is 1 / 6. A document with no rows in the train split has no totals, so it gets `nil` for each `_count` column and each ratio. The feature store is the exception, as [How the model gets feature-store values](#how-the-model-gets-feature-store-values) explains.

A [dataset enricher](dataset-enrichers.md) can add more columns, such as product data from the host app. It joins them by doc id after the steps above. An enricher column can be a feature-store feature too. `ltr:aggregate` one-hot encodes the text columns of an enricher after the join, as [One-hot columns](#one-hot-columns) explains. To use a text column as a feature-store feature, list its `<column>_<value>` flags in `feature_store.features`.

List the columns the model uses in `feature_store.features`:

```yaml
feature_store:
  include_in_deployment: true
  features:
    - purchase_count
    - view_count
```

## How the model gets feature-store values

With `feature_store.include_in_deployment: true`, deploy builds the feature store from the modelling CSV. For each document, it copies the value of each feature in `feature_store.features`. When `ssm.enabled` is `true`, it reads the feature names from SSM instead. The store leaves out `nil`, empty and `NaN` values. A document with no train rows has `nil` in the CSV, so deploy takes its value from `fallback_feature_totals` in the serving file. Each fallback total adds up the document's counts over its val and test rows, and has the same transforms applied. Every `*_count` feature gets a fallback. A conversion ratio gets one only when its denominator total is above 0. A document with no rows in any split has no value in the store.

The table shows the `view_count` and `purchase_conversion` values for four documents, with no transforms. Document A is the product from the table above. The numbers come from running `BehaviouralFeatureBuilder` and `FeatureStoreDeployer` on these rows.

| Document | Rows in the CSV | `view_count` in the CSV | `view_count` in the store | `purchase_conversion` in the store | Why |
|---|---|---|---|---|---|
| A | 2 train rows, 1 test row | 6 | 6 | 0.167 | It has train rows, so the store copies the CSV value. |
| B | 1 val row with 1 view and 1 purchase, 1 test row with 2 views | `nil` | 3 | 0.333 | It has no train rows, so the store uses the fallback totals from val and test. |
| C | 1 test row with 0 views | `nil` | 0 | no value | Its fallback `view_count` is 0, so the ratio has no fallback. |
| D | none | none | no value | no value | It has no rows, so it has no fallback totals. |

Training never saw documents like B and C, because they have no train rows. Their fallback values come from val and test queries only. By default those splits hold 30% of the queries and train holds 70%, so the values are on the small side of the train scale. No offline metric can check them, because the val and test rows carry the labels. The SageMaker deploy puts the store in the model package as `code/feature_store.json`. The local deploy, which `deploy.local: true` turns on, stores it in the model file as the XGBoost attribute `feature_store`. With any other value of `include_in_deployment`, neither deploy ships a store.

For each candidate and each feature in the feature list, the SageMaker endpoint and the local reranker pick the value in this order:

1. The value in the request fields, after the saved transform steps. A `null` value counts as no value.
2. Otherwise the value in the feature store for that doc id, if the store has the feature.
3. Otherwise `0` through the saved steps for a [one-hot column](#one-hot-columns), and `NaN` for any other feature. XGBoost treats `NaN` as a missing value.

So when the model has a feature store, the host does not need to send feature-store features. If it sends one, the request value is used. When the model has no store, the host must send every feature-store feature in the request fields. Send it raw in both cases, because the model transforms request values.

## Which features the model reads

Training picks the feature list and saves it in the model file. At inference, the SageMaker endpoint and the local reranker read the list from the model file. So a config change after training does not change the list until you train and deploy again.

Training picks the list in this order:

1. When `ssm.enabled` is `true`, it reads the list from the SSM `all_features` parameter, and it ignores the lists in the YAML.
2. Otherwise, when `optimized_features` is set and not empty, it uses that list as it is.
3. Otherwise, it joins `search_time_features`, the derived names from `feature_engineering` and `feature_store.features`, in that order, with duplicates removed.

Training then drops any name that is not a column of the modelling CSV, and logs a warning.

`optimized_features` is the full list of features that `ltr:optimize` kept. `ltr:optimize` writes it to the config file, so you don't set it by hand. The same run rewrites `search_time_features` with the kept search-time and derived features, and `feature_store.features` with the kept feature-store features. When SSM is on, it also saves the list to SSM as `all_features`. [Optimization](optimization.md#what-gets-written-back) lists every key it rewrites.

Once `optimized_features` is set, training uses it and not the other two lists. So an edit to `search_time_features` or `feature_store.features` does not reach training until `ltr:optimize` runs again. When SSM is off, the config loader logs a warning when `optimized_features` no longer matches those two lists. See [`optimized_features`](config.md#features) and [`ssm`](config.md#ssm).

## Feature transforms

`feature_transformations` changes the values of the columns it names, with `log1p`, `sqrt` or `z_score`. `ltr:aggregate` applies the transforms last, after it builds the `_rank` and `_relative_score` columns and the feature-store totals. It transforms only the features in the config's feature list, which is step 2 or step 3 in [Which features the model reads](#which-features-the-model-reads), even when SSM is on. It skips any other feature that `feature_transformations` names, and logs a warning. See [`feature_transformations`](config.md#feature_transformations).

Both inference backends repeat the transforms. `ltr:aggregate` saves the steps it applied in `<modelling_dataset_path without .csv>.serving.json`. A `z_score` step keeps the mean and the standard deviation of its column. Deploy copies the steps into the model file, as the XGBoost attribute `feature_transforms`. At inference, the backend first builds the `_rank` and `_relative_score` features from the raw request values. It then applies the steps to every value in the request fields, including values for feature-store features. So send raw values for every feature.

A value read from the feature store is never transformed at inference. The store is built from the transformed modelling CSV, so its values are already on the training scale.

Deploy raises `Ltr::ConfigurationError` when the `.serving.json` file is missing. Run `ltr:aggregate` again to write it. A model file without the `feature_transforms` attribute scores the request values as they are.

## One-hot columns

`ltr:aggregate` one-hot encodes each text column. It replaces the column with one `<column>_<value>` column for each value, which holds 1 for that value and 0 for any other. This includes the text columns from a `dataset_enricher`, which are encoded after the join. A request usually sends only the flag that is on, such as `query_type_brand` with value `1`.

In training, every other flag was `0`. So when the request fields and the feature store both leave out a one-hot column, the model uses `0`, not a missing value. A request value of `null` counts as left out. If `feature_transformations` lists the column, the `0` goes through the saved steps once. For example, a `z_score` step with a mean and standard deviation of `0.5` turns the `0` into `-1`, as in training.

`ltr:aggregate` saves the one-hot column names in the same `.serving.json` file, with `[]` when there are none. Deploy copies them into the model file, as the XGBoost attribute `one_hot_columns`. A model without that attribute leaves every missing feature as a missing value. Run `ltr:aggregate`, `ltr:train` and deploy again to get the `0` default.
