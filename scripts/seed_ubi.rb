# frozen_string_literal: true

require "bundler/setup"
require "opensearch"
require_relative "../config/ltr_host"

SEARCHES = 3000
PRODUCTS_PER_QUERY = 30
QUERIES = [
  "vitamin c", "magnesium", "fish oil", "probiotic", "vitamin d", "zinc", "melatonin", "turmeric",
  "collagen", "iron", "b12", "ashwagandha", "elderberry", "creatine", "protein powder", "multivitamin",
  "calcium", "biotin", "coq10", "omega 3", "vitamin k2", "quercetin", "nac", "lysine", "glutamine",
  "folate", "potassium", "selenium", "berberine", "curcumin", "magnesium glycinate", "vitamin e",
  "electrolytes", "l-theanine", "spirulina", "digestive enzymes", "iodine", "cinnamon", "gaba", "rhodiola"
].freeze

rng = Random.new(1967)
now = Time.now.utc
client = OpenSearch::Client.new(Ltr.config.opensearch_connect_options(
  ENV.fetch("OPENSEARCH_URL", "http://localhost:9200"), ENV["OPENSEARCH_USERNAME"], ENV["OPENSEARCH_PASSWORD"]
))

catalog = QUERIES.each_with_index.to_h do |text, query_index|
  products = Array.new(PRODUCTS_PER_QUERY) do |product_index|
    quality = rng.rand
    {
      id: format("p%02d-%02d", query_index, product_index),
      quality: quality,
      bm25_name: [2 + (8 * quality) + rng.rand(-4.0..4.0), 0].max.round(3),
      bm25_description: [1 + (5 * quality) + rng.rand(-3.0..3.0), 0].max.round(3),
    }
  end
  products.each do |product|
    product[:relevancy] = ((0.6 * product[:bm25_name]) + (0.4 * product[:bm25_description]) + rng.rand(-2.0..2.0)).round(3)
  end
  [text, products.sort_by { |product| -product[:relevancy] }]
end

documents = []
SEARCHES.times do |n|
  text = QUERIES.sample(random: rng)
  products = catalog.fetch(text)
  query_id = format("q-%04d", n)
  searched_at = now - rng.rand(0..(6 * 24 * 3600)) - 3600
  scores = products.to_h { |product| [product[:id], product.slice(:bm25_name, :bm25_description, :relevancy).transform_keys(&:to_s)] }
  documents << { _index: "ubi_queries", data: Ltr::Ubi.query(
    config: UBI_CONFIG, query_id: query_id, user_query: text, timestamp: searched_at, scores: scores, hit_ids: products.map { |product| product[:id] }
  ) }

  products.each_with_index do |product, position|
    next if position > 0 && rng.rand > 0.97**position
    next unless rng.rand < 0.03 + (0.9 * product[:quality]**2)

    actions = %w[view]
    actions << "add_to_cart" if rng.rand < 0.1 + (0.6 * product[:quality])
    actions << "purchase" if actions.include?("add_to_cart") && rng.rand < 0.2 + (0.6 * product[:quality])
    actions.each_with_index do |action, step|
      documents << { _index: "ubi_events", data: Ltr::Ubi.event(
        config: UBI_CONFIG, query_id: query_id, action_name: action, doc_id: product[:id], timestamp: searched_at + 10 + (30 * step)
      ) }
    end
  end
end

documents.each_slice(1000) do |slice|
  response = client.bulk(body: slice.map { |doc| { index: doc } }, refresh: true)
  abort "bulk load failed: #{response["items"].find { |item| item.values.first["error"] }}" if response["errors"]
end

FileUtils.mkdir_p("tmp/ltr")
truth = catalog.values.flatten.to_h { |product| [product[:id], product[:quality].round(4)] }
File.write("tmp/ltr/truth.json", JSON.pretty_generate(truth))

puts "queries: #{client.count(index: "ubi_queries")["count"]}"
puts "events: #{client.count(index: "ubi_events")["count"]}"
