# Run the pipelines locally

This guide trains a ranking model on your laptop and uses it to rerank one search. It needs no AWS account.

You will run OpenSearch in Docker and load fake search and click data. Then you run the three pipelines. At the end you compare the old and new order of one search. Expect about 20 minutes. Most of it is `bundle install` and the Docker image download. The three pipelines take about 30 seconds on the fake data. On the test machine, with the Docker image and gems already downloaded, the whole guide ran in about 95 seconds.

Every block is meant to be pasted in order, in one terminal. Each step ends with a check and the output it should print. The output is trimmed.

When you are done, the [AWS guide](run-on-aws.md) runs the same steps against S3, SSM and a SageMaker endpoint.

```mermaid
flowchart LR
  A[OpenSearch in Docker] --> B[scripts/seed_ubi.rb]
  B --> C[ltr:aggregate]
  C --> D[tmp/ltr/data/ltr_dataset.csv.gz]
  D --> E[ltr:optimize]
  E --> F[config/ltr/local.yml]
  F --> G[ltr:train]
  G --> H[tmp/ltr/models/ltr_model.ubj]
  H --> I[scripts/rerank.rb]
```

To learn the ideas behind each step, read [Learning to rank](learning-to-rank.md), [Labels from behavior](labels-from-behavior.md), [Features](features.md) and [Metrics](metrics.md). This guide does not repeat them.

## Before you start

You need Ruby 3.3 or newer, Bundler, and Docker with at least 4 GB of memory.

```bash
ruby -v
bundle -v
docker info --format '{{.MemTotal}}'
```

Expect (your versions can differ):

```text
ruby 3.3.3 (2024-06-12 revision f1c7b6f435) [arm64-darwin23]
4.0.23
8321138688
```

The last number is the memory Docker can use, in bytes. It must be at least `4294967296`. On macOS, raise it in Docker Desktop under Settings, Resources.

The `xgb` gem needs the OpenMP library. On macOS, install it:

```bash
brew install libomp
```

On Linux, OpenMP usually comes with the system. If Ruby later fails with a `libgomp` load error, install `libgomp1` (Debian and Ubuntu).

## Make a project

```bash
mkdir ltr-demo && cd ltr-demo
mkdir -p scripts config/ltr
cat > Gemfile <<'EOF'
source "https://rubygems.org"

gem "ltr"
gem "opensearch-ruby", ">= 4.0.0.pre.beta.5", "< 5.a"
gem "rake"
EOF
```

GCC 15 and newer need a flag to build `numo-narray` 0.9.2.1.
Run `bundle config set --local build.numo-narray --with-cflags=-std=gnu17` before `bundle install`.
GCC 14 and macOS need no flag.

```bash
bundle install
bundle exec ruby -e 'require "ltr"; puts Ltr::VERSION'
```

Expect:

```text
0.1.0
```

## Start OpenSearch

```bash
cat > docker-compose.yml <<'EOF'
services:
  opensearch:
    image: opensearchproject/opensearch:2.19.0
    environment:
      - discovery.type=single-node
      - DISABLE_SECURITY_PLUGIN=true
      - DISABLE_INSTALL_DEMO_CONFIG=true
      - OPENSEARCH_JAVA_OPTS=-Xms512m -Xmx512m
    ports:
      - "9200:9200"
    volumes:
      - opensearch-data:/usr/share/opensearch/data

volumes:
  opensearch-data:
EOF
```

The security plugin is off. This node is for your laptop only.

```bash
docker compose up -d
```

```bash
until curl -s localhost:9200 >/dev/null; do sleep 2; done
export OPENSEARCH_URL=http://localhost:9200
curl -s 'localhost:9200/_cluster/health?filter_path=status'
```

The config reads `OPENSEARCH_URL`. The `export` stops a value left in your shell from pointing the tools at another cluster. In a new terminal, run it again.

Expect `green` or `yellow`. Both are fine for one node:

```text
{"status":"yellow"}
```

## Create the UBI indices

The gem reads search and click data from two indices. Create them with explicit mappings.

```bash
cat > config/ltr/ubi_queries.mapping.json <<'EOF'
{
  "settings": { "number_of_replicas": 0 },
  "mappings": {
    "properties": {
      "query_id": { "type": "keyword" },
      "user_query": { "type": "keyword" },
      "timestamp": { "type": "date" },
      "query_attributes": { "type": "object", "enabled": false },
      "query_response_hit_ids": { "type": "keyword" }
    }
  }
}
EOF
cat > config/ltr/ubi_events.mapping.json <<'EOF'
{
  "settings": { "number_of_replicas": 0 },
  "mappings": {
    "properties": {
      "query_id": { "type": "keyword" },
      "action_name": { "type": "keyword" },
      "event_attributes": { "properties": { "doc_id": { "type": "keyword" } } },
      "timestamp": { "type": "date" }
    }
  }
}
EOF
curl -s -X PUT localhost:9200/ubi_queries -H 'Content-Type: application/json' -d @config/ltr/ubi_queries.mapping.json
echo
curl -s -X PUT localhost:9200/ubi_events -H 'Content-Type: application/json' -d @config/ltr/ubi_events.mapping.json
echo
```

Four fields need a specific type. [Required field types](ubi-documents.md#required-field-types) says which and what breaks without them. The mappings above already set them.

Expect:

```text
{"acknowledged":true,"shards_acknowledged":true,"index":"ubi_queries"}
{"acknowledged":true,"shards_acknowledged":true,"index":"ubi_events"}
```

## Load sample data

This script writes 3000 searches for 40 queries, with 30 products each. It uses the seed `1967`, so you get the same data as this guide.

Each product has a hidden quality from 0 to 1. The `bm25_name`, `bm25_description` and `relevancy` scores follow the quality, with noise. So the page order is good but not perfect.

Each search shows the products in `relevancy` order. A user looks down the page and reaches lower products less often. Better products get more `view`, `add_to_cart` and `purchase` events.

The seed script needs a loader for the field names. This file builds it as `UBI_CONFIG`. It points at the gem's `example_config.yml`, so it works before `config/ltr/base.yml` exists.

```bash
cat > config/ltr_host.rb <<'EOF'
require "ltr"

UBI_CONFIG = Ltr::ConfigLoader.new(
  base_config_path: File.join(Gem.loaded_specs["ltr"].full_gem_path, "lib/ltr/configuration/example_config.yml"),
  validate: false,
)
EOF
```

The script builds every document with `Ltr::Ubi.query` and `Ltr::Ubi.event`. It passes `UBI_CONFIG` as `config:` on each call. You can use the same two methods to log real searches. It also saves the hidden quality to `tmp/ltr/truth.json`, so the last step can score the new order.

Copy [`scripts/seed_ubi.rb`](../scripts/seed_ubi.rb) from the installed gem into `scripts/`. Then run it:

```bash
cp "$(bundle exec ruby -e 'require "ltr"; print File.join(Gem.loaded_specs["ltr"].full_gem_path, "scripts/seed_ubi.rb")')" scripts/seed_ubi.rb
bundle exec ruby scripts/seed_ubi.rb
```

Run the script once. A second run adds the same searches again. To start over, delete both indices and create them again.

Expect:

```text
queries: 3000
events: 42614
```

Check it from outside Ruby:

```bash
curl -s 'localhost:9200/ubi_events/_count?filter_path=count'
```

Expect:

```text
{"count":42614}
```

The timestamps fall in the last 7 days. The loader reads only the UTC days that run from `max_days_ago` days (30 by default) before the current UTC date through the current UTC date. The data also stays under `n_events`, which the next step raises.

## Write the config

The rake tasks never use the gem's own `example_config.yml`. A single config path must be a complete config. So copy the gem's default config into your project as `base.yml`. Then write a small override file with your settings.

```bash
cp "$(bundle exec ruby -e 'require "ltr"; print File.join(Gem.loaded_specs["ltr"].full_gem_path, "lib/ltr/configuration/example_config.yml")')" config/ltr/base.yml
cat > config/ltr/local.yml <<'EOF'
model:
  name: ltr-demo
  hyperparameters:
    n_estimators: 100

search_time_features:
  - relevancy
  - bm25_name
  - bm25_description

feature_store:
  features:
    - view_count
    - add_to_cart_count
    - purchase_count

ubi_data_loader:
  n_events: 50000
  opensearch:
    url: <%= ENV.fetch("OPENSEARCH_URL", "http://localhost:9200") %>
    username:
    password:

optimization:
  iterations: 10
  search_time_features:
    - relevancy
    - bm25_name
    - bm25_description
  feature_store_features:
    - view_count
    - add_to_cart_count
    - purchase_count
    - cart_conversion
    - purchase_conversion

deploy:
  local: true
EOF
```

The override lists only the keys that differ from `base.yml`, plus the three sections that `ltr:optimize` rewrites. `ltr:optimize` also adds an `optimized_features` list at the end of the file. It is merged over `base.yml`. Hashes merge key by key. Lists are replaced whole.

The override holds `model.hyperparameters`, `search_time_features` and `feature_store.features` on purpose. `ltr:optimize` rewrites those three sections in this file. It adds a section that is missing.

Every key is listed in the [Config reference](config.md). Other settings worth knowing:

- `iterations: 10` makes the optimizer finish in seconds. The default is 50.
- `n_events: 50000` is above the 42614 seeded events. The default is 10000, which would cut some of them.
- `deploy.local: true` saves the model to `tmp/ltr/models/ltr_model.ubj` when the `deploy.metric` score is at or above `deploy.minimum_metric_value`. See [Config](config.md#deploy).
- `dataset_builder.doc_id_field` stays `doc_id`, as in `base.yml`. `Ltr::Ubi.event` reads the loader that the seed script passes as `config:`. That loader must keep the same `doc_id_field` as the rake config. If you rename the field only in your override, the rake run reads a key the seeded events do not have, and `ltr:aggregate` stops with the `ArgumentError` listed under Troubleshooting.

## Add the rake tasks

```bash
cat > Rakefile <<'EOF'
require "bundler/setup"
require "ltr"
load "ltr/tasks/ltr.rake"
EOF
bundle exec rake -T ltr
```

Expect:

```text
rake ltr:aggregate[base_config,override_config]  # Run the LTR dataset aggregation pipeline
rake ltr:optimize[base_config,override_config]   # Run the LTR feature and hyperparameter optimization pipeline
rake ltr:train[base_config,override_config]      # Run the LTR training pipeline and deploy when the gates pass
```

## Build the dataset

```bash
bundle exec rake "ltr:aggregate[config/ltr/base.yml,config/ltr/local.yml]" 2>&1 | grep "ltr:aggregate" | sed 's/.*INFO -- : //'
```

Expect:

```text
ltr:aggregate base config: config/ltr/base.yml, override config: config/ltr/local.yml
ltr:aggregate wrote 1182 rows to tmp/ltr/data/ltr_dataset.csv
```

The file on disk is `tmp/ltr/data/ltr_dataset.csv.gz`. Look at a few columns:

```bash
gzip -dc tmp/ltr/data/ltr_dataset.csv.gz | sed -n '1,3p' | cut -d, -f1-3,6-8,14
```

Expect:

```text
qid,user_query,doc_id,purchase_count,add_to_cart_count,view_count,label
9,gaba,p38-09,0.0,0.0,3.0,1.0235659679258786
9,gaba,p38-08,4.0,11.0,26.0,1.0079293494519408
```

The columns of the file are listed in [Data contracts](dataset-csv.md).

## Pick features and hyperparameters

Save a copy of the override first. Then the change is easy to see.

```bash
cp config/ltr/local.yml tmp/ltr/local.before.yml
bundle exec rake "ltr:optimize[config/ltr/base.yml,config/ltr/local.yml]" 2>&1 | grep "ltr:optimize" | sed 's/.*INFO -- : //'
```

Expect:

```text
ltr:optimize base config: config/ltr/base.yml, override config: config/ltr/local.yml
ltr:optimize search_time_features: ["bm25_name", "relevancy_rank", "bm25_name_rank", "bm25_description_rank", "bm25_name_relative_score", "bm25_description_relative_score"]
ltr:optimize feature_store_features: ["view_count", "add_to_cart_count", "purchase_count", "cart_conversion"]
ltr:optimize hyperparameters: {:eval_metric=>"ndcg@12", ..., :learning_rate=>0.1548363423787587, :max_depth=>8, ..., :min_child_weight=>8, :subsample=>0.7853837193293272, :colsample_bytree=>0.6416115033241546}
```

This step took about 4 seconds on the test machine. The optimizer dropped the features that did not help. It also tuned five hyperparameters. It wrote the result back into `config/ltr/local.yml`:

```bash
diff -U1 tmp/ltr/local.before.yml config/ltr/local.yml || true
```

Expect:

```text
--- tmp/ltr/local.before.yml
+++ config/ltr/local.yml
@@ -3,8 +3,23 @@
   hyperparameters:
+    eval_metric: ndcg@12
+    lambdarank_unbiased: true
+    ndcg_exp_gain: false
+    objective: rank:ndcg
     n_estimators: 100
+    learning_rate: 0.1548363423787587
+    max_depth: 8
+    lambdarank_num_pair_per_sample: 12
+    early_stopping_rounds: 20
+    verbose_eval: 10
+    min_child_weight: 8
+    subsample: 0.7853837193293272
+    colsample_bytree: 0.6416115033241546
 
 search_time_features:
-  - relevancy
   - bm25_name
-  - bm25_description
+  - relevancy_rank
+  - bm25_name_rank
+  - bm25_description_rank
+  - bm25_name_relative_score
+  - bm25_description_relative_score
 
@@ -15,2 +30,3 @@
     - purchase_count
+    - cart_conversion
 
@@ -38 +54,13 @@
   local: true
+
+optimized_features:
+  - bm25_name
+  - relevancy_rank
+  - bm25_name_rank
+  - bm25_description_rank
+  - bm25_name_relative_score
+  - bm25_description_relative_score
+  - view_count
+  - add_to_cart_count
+  - purchase_count
+  - cart_conversion
```

The optimizer writes the full set of hyperparameters, not only the tuned ones. So `objective` and `eval_metric` stay in the file. It also appends `optimized_features`, the exact list that `ltr:train` trains on.

Your numbers can differ from the ones above if the data differs. With the seed `1967` they should match.

## Train

```bash
bundle exec rake "ltr:train[config/ltr/base.yml,config/ltr/local.yml]" 2>&1 | grep "ltr:train" | sed 's/.*INFO -- : //'
```

Expect:

```text
ltr:train base config: config/ltr/base.yml, override config: config/ltr/local.yml
ltr:train metrics: {"map@10"=>0.5348, "mrr@10"=>1.0, "ndcg"=>0.9829, "ndcg@5"=>0.9462, "ndcg@12"=>0.952, "precision"=>0.3955, "precision@5"=>0.8667, "recall@5"=>0.394}
ltr:train sagemaker deploy: deployed=false, reason=disabled
ltr:train local deploy: deployed=true, reason=local_saved, path=/.../ltr-demo/tmp/ltr/models/ltr_model.ubj
```

The `ndcg@12` is near 1. That is too good to be true, and it is. The label and the stored features (such as `cart_conversion`) both come from the same click events. A real dataset scores lower. Treat the number as a sign that the pipeline ran, not as a measure of quality.

The model score that matters is the last step, where the new order is checked against the hidden quality.

## Rerank a search

`scripts/rerank.rb` takes one query. It reads the latest search for that query from OpenSearch. It sends the products and their features to `Ltr::Inference::Base.call`. Then it prints the new order and scores both orders against the hidden quality.

### What the script sends for a stored feature

The saved model holds a feature store, because `base.yml` sets `feature_store.include_in_deployment: true`. The script reads the stored features (here `view_count`, `add_to_cart_count`, `purchase_count` and `cart_conversion`) from the first dataset row of each product and sends them with the product. `Ltr::Data::Csv.read` reads an empty cell in that row as `Float::NAN`. `LocalReranker` reads a `NaN` the same as a left-out field, so it looks the feature up in the store. The table shows what the model gets for one stored feature of one product.

| Product | Script sends | Model gets |
|---|---|---|
| In the dataset, with a value in its first row | that value | that value |
| In the dataset, with `NaN` in its first row, and the store has a value | `NaN` | the store value |
| In the dataset, with `NaN` in its first row, and the store has no value | `NaN` | a missing value, as XGBoost saw for an empty cell in training |
| Absent from the dataset | `0` | `0`, because the reranker reads the store only when no number is sent |

This copy is right only because the walkthrough sets no `feature_transformations`. See the [request rules](inference.md#rules-for-fields).

```bash
cat > scripts/rerank.rb <<'EOF'
require "bundler/setup"
require "ltr"
require "opensearch"

Ltr.config.logger = Logger.new(nil)
config = Ltr::ConfigLoader.new(base_config_path: "config/ltr/base.yml", override_config_path: "config/ltr/local.yml")
client = OpenSearch::Client.new(Ltr.config.opensearch_connect_options(
  ENV.fetch("OPENSEARCH_URL", "http://localhost:9200"), ENV["OPENSEARCH_USERNAME"], ENV["OPENSEARCH_PASSWORD"]
))
quality = JSON.parse(File.read("tmp/ltr/truth.json"))

doc_id_field = config.doc_id_field
stored = {}
Ltr::Data::Csv.read(config).to_a.each do |row|
  stored[row[doc_id_field]] ||= row.slice(*config.feature_store_features)
end
no_history = config.feature_store_features.to_h { |name| [name, 0] }

def ndcg_at(k, ids, quality)
  dcg = ->(list) { list.first(k).each_with_index.sum { |id, i| quality.fetch(id) / Math.log2(i + 2) } }
  dcg.call(ids) / dcg.call(ids.sort_by { |id| -quality[id] })
end

def rerank(user_query, client, config, stored, no_history)
  search = client.search(
    index: "ubi_queries",
    body: { size: 1, query: { term: { user_query: user_query } }, sort: [{ timestamp: :desc }] }
  ).dig("hits", "hits", 0, "_source") or abort "no search found for #{user_query.inspect}"
  hit_ids = search.fetch("query_response_hit_ids")
  scores = search.dig("query_attributes", "scores")

  items = hit_ids.map do |id|
    features = scores.fetch(id).merge(stored.fetch(id, no_history))
    { "id" => id, "fields" => features.map { |name, value| { "name" => name, "value" => value } } }
  end
  response = Ltr::Inference::Base.call(items, config)
  [hit_ids, response.fetch("items").map { |item| item["item"] }]
end

if ARGV.first == "--all"
  user_queries = client.search(index: "ubi_queries", body: { size: 0, aggs: { q: { terms: { field: "user_query", size: 100 } } } })
    .dig("aggregations", "q", "buckets").map { |bucket| bucket["key"] }
  results = user_queries.map do |user_query|
    old_ids, new_ids = rerank(user_query, client, config, stored, no_history)
    [ndcg_at(10, old_ids, quality), ndcg_at(10, new_ids, quality)]
  end
  puts format("queries: %d, improved: %d", results.size, results.count { |old, new| new > old })
  puts format("mean NDCG@10 old order: %.3f", results.sum { |old, _| old } / results.size)
  puts format("mean NDCG@10 new order: %.3f", results.sum { |_, new| new } / results.size)
else
  user_query = ARGV.fetch(0) { abort 'usage: bundle exec ruby scripts/rerank.rb "magnesium" or --all' }
  old_ids, new_ids = rerank(user_query, client, config, stored, no_history)
  puts format("%-10s %9s %9s %8s", "product", "old rank", "new rank", "quality")
  new_ids.first(10).each do |id|
    puts format("%-10s %9d %9d %8.3f", id, old_ids.index(id) + 1, new_ids.index(id) + 1, quality.fetch(id))
  end
  puts format("NDCG@10 old order: %.3f", ndcg_at(10, old_ids, quality))
  puts format("NDCG@10 new order: %.3f", ndcg_at(10, new_ids, quality))
end
EOF
bundle exec ruby scripts/rerank.rb magnesium
```

Expect:

```text
product     old rank  new rank  quality
p01-15             3         1    0.864
p01-29             2         2    0.973
p01-23             1         3    0.944
p01-25             6         4    0.918
p01-11             4         5    0.739
p01-06             8         6    0.757
p01-16             5         7    0.523
p01-24             7         8    0.668
p01-00            13         9    0.814
p01-07            15        10    0.775
NDCG@10 old order: 0.944
NDCG@10 new order: 0.972
```

The table lists the top 10 products of the new order. `old rank` is where the page showed the product. `quality` is the hidden quality. Good products move up. NDCG@10 is 1 when the order matches the hidden quality.

Run it over all 40 queries:

```bash
bundle exec ruby scripts/rerank.rb --all
```

Expect:

```text
queries: 40, improved: 39
mean NDCG@10 old order: 0.878
mean NDCG@10 new order: 0.960
```

One query gets worse. The model sees only a few stored features, and the click counts are noisy. The model also trained on most of these queries, so this score looks better than it would on new queries.

[Inference](inference.md) explains how to call the model from your own code, and [the request and response](inference.md#inference-request) are listed there.

## Next steps

- Log real searches and clicks with `Ltr::Ubi.query` and `Ltr::Ubi.event`. The seed script shows the call.
- For a large pull from OpenSearch, set `dataset_builder.aggregation_engine: sqlite`. It keeps the events on disk, not in memory. Add `gem "sqlite3", "~> 2.0"` to your `Gemfile` first.
- Try another label with `label_transformer.class`. [Labels from behavior](labels-from-behavior.md) explains the options.
- Set `dataset_builder.cascade_cutoff: false` to keep products that users never reached. They become label 0 examples.
- Run the same pipelines on AWS with the [AWS guide](run-on-aws.md).

## Clean up

```bash
docker compose down -v
rm -rf tmp/ltr
```

`down -v` also deletes the OpenSearch data volume.

## Troubleshooting

| What you see | Cause | Fix |
|---|---|---|
| A load error that names `libomp.dylib` or `libgomp` | The OpenMP library is missing. | macOS: `brew install libomp`. Debian or Ubuntu: `apt install libgomp1`. |
| `bind: address already in use` for port 9200 | Another OpenSearch is running. | Stop it, or change `"9200:9200"` in `docker-compose.yml` and use the new port in `OPENSEARCH_URL`. |
| The OpenSearch container exits with code 137 | Docker ran out of memory. | Give Docker at least 4 GB, then run `docker compose up -d` again. |
| `OpenSearch URL is required` | `ubi_data_loader.opensearch.url` is empty. | Use the override from this guide. It sets the URL. |
| `ltr:train needs a config path` | The task got no config path. | Pass both paths: `"ltr:train[config/ltr/base.yml,config/ltr/local.yml]"`. |
| A run uses the wrong config when you pass one path | `LTR_CONFIG` is set in your shell. The one path then counts as the override. | Run `unset LTR_CONFIG`, or pass both paths. |
| `ArgumentError: UBI queries cannot be empty` and `Events loaded: 0 total events` in the log (`ruby` engine) | The index is empty, its events are outside the date range, or none has an action the loader counts. The loader ignores `impression` events. | Count events with `curl 'localhost:9200/ubi_events/_count'`. Check the `timestamp` values and raise `ubi_data_loader.max_days_ago` in the override if the events are too old. Check that events use an action named by a numerator or denominator in `dataset_builder.conversion_rate_targets`. |
| `ArgumentError: UBI events cannot be empty (no cascade-action events staged)` and `Staged 0 cascade-action event rows, 0 unique query IDs` in the log (`sqlite` engine) | No event matched the date and action filters, or every matching event has a blank query ID. The log has no `Events loaded` line. | Start with the checks for the `ruby` engine. Check that matching events have a query ID in the field named by `dataset_builder.query_id_field` (default `query_id`). |
| `Faraday::ConnectionFailed: Failed to open TCP connection to <host>:<port>` after 5 `OpenSearch request failed (attempt n/5)` warnings, with 100 seconds of waits between attempts, plus the time each attempt takes | Nothing answers at the URL in `ubi_data_loader.opensearch.url`. The error names the host and port but not the key. | Check `ubi_data_loader.opensearch.url` and `OPENSEARCH_URL`. Run `docker compose up -d` if the container is down. The old dataset and model stay in place. |
| `ltr:aggregate` ends without a line saying it wrote the dataset | The command filters for `ltr:aggregate`, which hides warnings such as `OpenSearch request failed`. | Rerun the `ltr:aggregate` command without the `grep` and `sed` pipes to see the full output. |
| <code>ArgumentError: No ubi_queries record has query_response_hit_ids. Check dataset_builder.hit_ids_field.</code> | No query document has hit ids under that field. | Check `dataset_builder.hit_ids_field`. Index queries with `Ltr::Ubi.query`. It requires `hit_ids:`. |
| <code>ArgumentError: None of the &lt;n&gt; events has `event_attributes.&lt;field&gt;`.</code> | No cascade-action event has the doc id under that field. This is the value of `dataset_builder.doc_id_field`. Events of other actions are not counted. | Check `dataset_builder.doc_id_field`. Index events with `Ltr::Ubi.event`. |
| `search_phase_execution_exception` with `No mapping found for [timestamp] in order to sort on` | The events index was created without the `timestamp` mapping. OpenSearch answers with HTTP 400, so the loader raises it at once. | Delete both indices. Create them again with the mapping files above. |
| `bulk load failed: ... Limit of total fields [1000]` | `ubi_queries` has no mapping, or `query_attributes` is not `enabled: false`. | Delete both indices. Create them again with the mappings above. |
| `Missing features in dataset: ...` warning in the log | A feature in the config is not a column of the CSV. The listed features are skipped. | Check the feature names in the config against the CSV columns. |
