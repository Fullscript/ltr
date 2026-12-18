# Glossary

This is the master list of the terms the docs use, and the glossary on each page repeats its wording.

| Term | Meaning |
|---|---|
| Aggregation engine | The code that joins the UBI queries and events into one row for each query group and document. `dataset_builder.aggregation_engine` picks it, `ruby` (default) or `sqlite`. The `ruby` engine keeps the data in memory. The `sqlite` engine keeps it in a SQLite database. |
| BM25 | A text match score that OpenSearch computes for one field of a document, such as `bm25_name` for the product name. The host app logs it and sends it as a search-time feature. |
| Candidate | One document that OpenSearch returned for a search. The model gives each candidate a `score`. |
| Cascade | The rule that decides which documents a user examined in a session. Every document at or above the deepest position with a cascade action is examined. The documents below it are dropped unless `dataset_builder.cascade_cutoff` is `false`. |
| Cascade action | A configured action other than `impression`. The loaders read only the events of cascade actions, and the cascade cutoff uses only them. |
| Config loader | An `Ltr::ConfigLoader`, the object that holds the pipeline config. It reads the base YAML file, merges an optional override file on top, runs ERB and checks the values. |
| Configured action | An action that a `dataset_builder.conversion_rate_targets` entry names as a `numerator` or a `denominator`. The `_count` suffix is left off the name, so `view_count` gives the action `view`. `impression` is a configured action when a rate target names `impression_count`. |
| Conversion feature | A ratio of two summed `_count` columns, such as `cart_conversion`. `dataset_builder.conversion_features` lists them. It is a feature-store feature, not part of the label. |
| Conversion-rate target | One entry in `dataset_builder.conversion_rate_targets`. It defines a rate, `numerator / denominator`, with a `weight` and a smoothing strength `nu`. |
| Data split | One of `train`, `val` and `test`. Every row for a `user_query` goes into the same split. |
| DCG, IDCG | Discounted Cumulative Gain adds up each document's gain times `1 / log2(rank + 1)`. IDCG is the DCG of the best possible (or Ideal) order for the query. |
| Deploy | The last step of `ltr:train`, which saves the trained model so it can rerank searches. `deploy.enabled` sends it to a SageMaker endpoint when the metric passes `deploy.minimum_metric_value`. `deploy.local` saves it to `deploy.local_path` when the metric passes the same minimum. |
| Derived search-time feature | A `_rank` or `_relative_score` column that compares a document's score with the other candidates in one search request. `feature_engineering` names the methods, `rank` and `relative_score`. The gem recomputes the columns at inference. |
| Feature | A named number that describes one candidate, such as `bm25_name` or `purchase_count`. For each candidate, the model reads one value for each feature it uses. |
| Feature list | The names of the features the model reads, in order. Training picks the list and saves it in the model file. |
| Feature store | A table of feature-store values that deploy ships with the model when `feature_store.include_in_deployment` is `true`. Inference looks up a value in it by feature name and doc id, only when the request fields have no value for that feature. |
| Feature transform | A `log1p`, `sqrt` or `z_score` step that `feature_transformations` applies to a feature column. Inference repeats the same steps on every value in the request fields. |
| Feature-store feature | A value that describes the document for every query, such as `purchase_count`. `feature_store.features` lists them. Inference takes the value from the request fields, or from the feature store when the request has none. |
| Gain | The amount a document adds to DCG before the rank discount. With `ndcg_exp_gain: false`, as in the shipped config, the gain is the label. Otherwise it is `2^label - 1`. |
| Hit ids | The list of doc ids that one search showed, in the order the page showed them. The loader reads it from the field that `dataset_builder.hit_ids_field` names, which defaults to `query_response_hit_ids`. A doc's position is its place in that list, counted from 1. |
| Host app | The app that runs the search in OpenSearch, logs it to UBI and calls the gem to rerank the results. |
| Hyperparameter | A training setting that the model does not learn from the data, such as `max_depth` or `learning_rate`. The config keeps them under `model.hyperparameters`. `ltr:optimize` searches for better values. |
| Impression | One session in which the cascade marks a document as examined. A document gets at most one impression per session. |
| `label` | The target value for training the model. |
| Label transformer | The class in `label_transformer.class` that turns `raw_label` into `label`. |
| LambdaMART | The pairwise ranking method behind the XGBoost `rank:ndcg` objective. |
| Local reranker | `Ltr::Inference::LocalReranker`, the inference backend that scores candidates inside the host app's own process. It loads the model file from `deploy.local_path` by default. |
| Model file | The file that holds the trained model. It also holds the feature list, the feature transform steps and the one-hot column names. XGBoost picks the file format from the extension, so a `.ubj` path gives UBJSON and a `.json` path gives JSON. A local model file can also hold the feature store, in the XGBoost attribute `feature_store`. |
| Model package | The `model.tar.gz` file that the SageMaker deploy uploads to S3. It holds the model file as `xgboost-model.ubj` and the Python scoring code under `code/`. |
| Modelling CSV | The gzipped CSV that `ltr:aggregate` writes to `training.modelling_dataset_path` with `.gz` added. It has one row for each document in each query group, and a column for each feature. |
| NDCG | Normalized DCG, which is DCG divided by IDCG. It runs from 0 to 1. |
| Negative | A document with 0 impressions in every session of its query group. It is kept only when `dataset_builder.cascade_cutoff` is `false`. Its `raw_label` and `label` are 0. |
| One-hot column | A `<column>_<value>` column that `ltr:aggregate` makes from a text column, such as `query_type_brand`. It holds 1 for that value and 0 for any other. |
| OpenSearch | The search engine that runs the search and returns the candidates. It also holds the UBI indices that the dataset pipeline reads. |
| Payload | The data the host app passes to an inference backend to rerank one search. It holds one item for each candidate, as an array for the local reranker or under `items` for the SageMaker endpoint. |
| Pipeline | One of the three entry points: dataset, optimize and modelling. None of them calls another. |
| `qid` | The id of one query group. The gem numbers the kept groups from 1 with no gaps, after `min_documents_per_query` drops the small ones. |
| Query group | All rows that share a `qid`. A group holds the candidate documents for one `user_query` and one value of each `dataset_builder.additional_qid_fields` field. XGBoost builds pairs only inside a group. |
| `raw_label` | The sum of `weight × smoothed rate` over the conversion-rate targets. It is the label before any transformer. |
| Relevance grade | The `label` at or above which a document counts as relevant for `map`, `mrr`, `precision` and `recall`. It comes from `evaluation.min_relevance_grade`, or from `evaluation.min_relevance_percentile`. `ndcg` does not use it. |
| Request fields | The `fields` list of `{ "name": ..., "value": ... }` pairs that the host app sends with each candidate when it asks the model to rerank. Inference uses a value from them before it looks in the feature store. |
| Rerank | To put the candidates from OpenSearch in a new order. They are sorted by the `score` the model gives each one, highest first. |
| S3 | Amazon S3, the AWS file storage service. It can hold the modelling CSV, the serving file and the model package. |
| SageMaker endpoint | The AWS SageMaker endpoint that the SageMaker deploy creates, named `<model.name>-endpoint`. `Ltr::Inference::SagemakerClient` sends it the payload and gets the scores back. |
| Search-time feature | A score the search engine computes for each query and document, such as `bm25_name`. The host logs it in `query_attributes.scores` for training and sends it in the request fields at query time. `search_time_features` lists them. |
| Serving file | The `<modelling_dataset_path without .csv>.serving.json` file that `ltr:aggregate` writes next to the modelling CSV. It holds the feature transform steps and the one-hot column names. Deploy copies both into the model file. |
| Session | One search by one user, which is one record in the queries index. The docs also call it a query record. |
| Shipped | The value in `lib/ltr/configuration/example_config.yml`. It can differ from the value the code uses when the key is missing. |
| SQLite | A database that keeps its data in one file on disk. The `sqlite` aggregation engine uses it through the `sqlite3` gem. |
| SSM | AWS Systems Manager Parameter Store. When `ssm.enabled` is `true`, the optimize pipeline writes its chosen features and hyperparameters there, and the modelling pipeline reads them. |
| Staging folder | The folder `ltr-aggregation-*` that one `sqlite` run makes under `dataset_aggregation.staging_root`. It holds the SQLite database and its temporary files. The run deletes it when it ends or fails. |
| UBI | User Behavior Insights, the query and event logs that the host app writes to OpenSearch. The shipped index names are `ubi_queries` and `ubi_events`. |
| XGBoost | The gradient-boosted tree library that trains the model and scores the candidates. The gem uses its `rank:ndcg` objective. |
