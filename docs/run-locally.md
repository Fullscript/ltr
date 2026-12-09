# Run the pipelines locally

This guide trains a ranking model on your laptop and uses it to rerank one search. It needs no AWS account.

The guide starts OpenSearch in Docker and loads fake search and click data into it. Then it runs the three pipelines and compares the old and new order of one search. Allow about 20 minutes.

Paste the commands in order in one terminal. Example output can differ.

```mermaid
---
config:
  flowchart:
    wrappingWidth: 480
---
flowchart TB
  A[OpenSearch in Docker] --> B[scripts/seed_ubi.rb]
  B --> C[ltr:aggregate]
  C --> D[(tmp/ltr/data/ltr_dataset.csv.gz)]
  D --> E[ltr:optimize]
  E --> F[(config/ltr/local.yml)]
  F --> G[ltr:train]
  G --> H[(tmp/ltr/models/ltr_model.ubj)]
  H --> I[scripts/rerank.rb]

  classDef default fill:#f7f7f7,stroke:#525b66,stroke-width:1.5px,color:#1f2937
  classDef external fill:#cbd2d9,stroke:#465462,stroke-width:1.5px,color:#17212b
  class A external
```

To learn the ideas behind each step, read [Learning to rank](learning-to-rank.md), [Labels from behavior](labels-from-behavior.md), [Features](features.md) and [Metrics](metrics.md).

## Before you start

You need Ruby 3.3 or newer, Bundler, and Docker with at least 4 GB of memory.

```bash
ruby -v
bundle -v
docker info --format '{{.MemTotal}}'
```

Expect output like this (the Bundler version is omitted):

```text
ruby 3.3.3 (2024-06-12 revision f1c7b6f435) [arm64-darwin23]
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
0.2.0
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

The security plugin is off. Docker publishes port `9200`, so use this node only on a trusted network.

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

Expect:

```text
{"acknowledged":true,"shards_acknowledged":true,"index":"ubi_queries"}
{"acknowledged":true,"shards_acknowledged":true,"index":"ubi_events"}
```

## Load sample data

The script writes 3000 searches for 40 queries, with 30 results each. It uses the seed `1967` and saves a hidden quality score for each result.

Create the config loader the script needs:

```bash
cat > config/ltr_host.rb <<'EOF'
require "ltr"

UBI_CONFIG = Ltr::ConfigLoader.new(
  base_config_path: File.join(Gem.loaded_specs["ltr"].full_gem_path, "lib/ltr/configuration/example_config.yml"),
  validate: false,
)
EOF
```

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

## Write the config

Copy the gem's default config into your project. Then write an override with the local settings:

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

`ltr:optimize` writes its choices to `config/ltr/local.yml`. See the [config reference](config.md) for the settings.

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
ltr:aggregate wrote 1182 rows to /.../ltr-demo/tmp/ltr/data/ltr_dataset.csv
```

The file on disk is `tmp/ltr/data/ltr_dataset.csv.gz`. Look at a few columns:

```bash
gzip -dc tmp/ltr/data/ltr_dataset.csv.gz | sed -n '1,3p' | cut -d, -f1-3,6-8,14
```

Expect:

```text
qid,user_query,doc_id,view_count,add_to_cart_count,purchase_count,label
10,gaba,p38-09,3.0,0.0,0.0,1.0235659679258786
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
ltr:optimize search_time_features: ["bm25_name", "relevancy_rank", "bm25_name_rank", "bm25_description_rank", "bm25_name_relative_score", "bm25_description_relative_score"]
ltr:optimize feature_store_features: ["view_count", "add_to_cart_count", "purchase_count", "cart_conversion"]
```

Check the changes to `config/ltr/local.yml`:

```bash
diff -U1 tmp/ltr/local.before.yml config/ltr/local.yml || true
```

Expect:

```text
--- tmp/ltr/local.before.yml
+++ config/ltr/local.yml
...
 search_time_features:
-  - relevancy
   - bm25_name
-  - bm25_description
+  - relevancy_rank
+  - bm25_name_rank
+  - bm25_description_rank
+  - bm25_name_relative_score
+  - bm25_description_relative_score
...
     - purchase_count
+    - cart_conversion
...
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

Your numbers can differ from the ones above if the data differs. With the seed `1967` they should match.

## Train

```bash
bundle exec rake "ltr:train[config/ltr/base.yml,config/ltr/local.yml]" 2>&1 | grep "ltr:train" | sed 's/.*INFO -- : //'
```

Expect:

```text
ltr:train metrics: {"map@10"=>0.5348, "mrr@10"=>1.0, "ndcg"=>0.9829, "ndcg@5"=>0.9462, "ndcg@12"=>0.952, "precision"=>0.3955, "precision@5"=>0.8667, "recall@5"=>0.394}
ltr:train local deploy: deployed=true, reason=local_saved, path=/.../ltr-demo/tmp/ltr/models/ltr_model.ubj
```

The `ndcg@12` is near 1, which is too good to be true. The label and the stored features (such as `cart_conversion`) both come from the same click events. A real dataset scores lower.

## Rerank a search

Create and run the script to compare the old and new order for one search. See [where each feature value comes from](inference.md#where-each-feature-value-comes-from) for how inference uses the values.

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

`old rank` is where the page showed the product, and `quality` is the hidden quality. The scores compare each order with the hidden quality. See [Metrics](metrics.md) for NDCG. Optionally, run all 40 queries:

```bash
bundle exec ruby scripts/rerank.rb --all
```

Expect:

```text
queries: 40, improved: 39
mean NDCG@10 old order: 0.878
mean NDCG@10 new order: 0.960
```

The model trained on most of these queries. These scores do not measure its quality on new queries.

## Next steps

- Log real searches and clicks with `Ltr::Ubi.query` and `Ltr::Ubi.event`. See [UBI documents](ubi-documents.md).
- Use the model from your own code. See [Inference](inference.md).
- Run the pipelines on AWS with the [AWS guide](run-on-aws.md).

## Clean up

```bash
docker compose down -v
rm -rf tmp/ltr
```

`down -v` also deletes the OpenSearch data volume.
