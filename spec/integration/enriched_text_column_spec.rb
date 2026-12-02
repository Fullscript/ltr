# frozen_string_literal: true

require "spec_helper"

RSpec.describe "LTR text column from an enricher, aggregate to rerank" do
  include_context "tmp_file_helper"

  let(:model_path) { File.join(Dir.pwd, "model.ubj") }
  let(:dataset_path) { File.join(Dir.pwd, "dataset.csv") }

  let(:built_dataset) do
    Rover::DataFrame.new([
      { "qid" => 1, "doc_id" => "doc-a", "feature1" => 0.9, "label" => 1, "split" => "train" },
      { "qid" => 1, "doc_id" => "doc-b", "feature1" => 0.2, "label" => 0, "split" => "train" },
      { "qid" => 1, "doc_id" => "doc-c", "feature1" => 0.1, "label" => 0, "split" => "train" },
      { "qid" => 2, "doc_id" => "doc-a", "feature1" => 0.8, "label" => 1, "split" => "train" },
      { "qid" => 2, "doc_id" => "doc-b", "feature1" => 0.3, "label" => 0, "split" => "train" },
      { "qid" => 2, "doc_id" => "doc-c", "feature1" => 0.4, "label" => 0, "split" => "train" },
      { "qid" => 3, "doc_id" => "doc-a", "feature1" => 0.7, "label" => 1, "split" => "test" },
      { "qid" => 3, "doc_id" => "doc-b", "feature1" => 0.2, "label" => 0, "split" => "test" },
      { "qid" => 3, "doc_id" => "doc-c", "feature1" => 0.1, "label" => 0, "split" => "test" },
    ])
  end

  let(:config) do
    file = Tempfile.new(["config", ".yml"])
    file.write({
      "seed" => 1,
      "model" => {
        "name" => "enriched-text",
        "hyperparameters" => {
          "objective" => "rank:ndcg", "eval_metric" => "ndcg", "n_estimators" => 5,
          "learning_rate" => 0.3, "max_depth" => 3, "verbose_eval" => false
        },
      },
      "dataset_builder" => { "doc_id_field" => "doc_id" },
      "dataset_enricher" => { "class" => "EnrichedTextColumnSpec::Enricher" },
      "training" => { "modelling_dataset_path" => dataset_path },
      "deploy" => { "local" => true, "local_path" => model_path, "metric" => "ndcg", "minimum_metric_value" => 0.0 },
      "search_time_features" => %w[feature1],
      "feature_store" => { "features" => %w[brand_acme brand_zeta], "include_in_deployment" => true },
      "evaluation" => { "metrics" => ["ndcg"], "min_relevance_grade" => 1 },
    }.to_yaml)
    file.rewind
    Ltr::ConfigLoader.new(base_config_path: file.path, validate: false)
  end

  before do
    stub_const("EnrichedTextColumnSpec::Enricher", Class.new(Ltr::DatasetAggregation::DatasetEnricher) do
      def fetch_features(_unique_doc_ids)
        Rover::DataFrame.new({ "doc_id" => ["doc-a", "doc-b"], "brand" => ["acme", "zeta"] })
      end
    end)
    builder = instance_double(Ltr::DatasetAggregation::DatasetBuilder, call: built_dataset, feature_transform_steps: [], one_hot_columns: [], fallback_feature_totals: {})
    allow(Ltr::DatasetAggregation::UbiDataLoader).to receive(:call)
    allow(Ltr::DatasetAggregation::DatasetBuilder).to receive(:new).and_return(builder)
  end

  after do
    Ltr::Inference::LocalReranker.reset!
  end

  def rerank(fields_by_doc)
    items = fields_by_doc.map { |id, fields| { "id" => id, "fields" => fields.map { |name, value| { "name" => name, "value" => value } } } }
    Ltr::Inference::LocalReranker.call(items, config)["items"].to_h { |item| [item["id"], item["score"]] }
  end

  it "writes the flag names to the serving file, trains on them, and scores a doc missing from the store with the flags at 0" do
    Ltr::DatasetAggregation::DatasetPipeline.call(config)

    expect(Ltr::Features::TransformStore.read_dataset(config)["one_hot_columns"]).to eq(["brand_acme", "brand_zeta"])

    booster = Ltr::Train::XgbTrainer.call(config)
    Ltr::Features::TransformStore.write_model_attributes(booster, config)
    Ltr::Deploy::LocalDeployer.call(config: config, booster: booster)
    expect(booster.feature_names).to eq(["feature1", "brand_acme", "brand_zeta"])

    from_store = rerank("doc-unknown" => { "feature1" => 0.5 })
    from_request = rerank("doc-unknown" => { "feature1" => 0.5, "brand_acme" => 0, "brand_zeta" => 0 })

    expect(from_store).to eq(from_request)
  end

  it "writes a flag for each value of a column that mixes strings with numbers" do
    stub_const("EnrichedTextColumnSpec::Enricher", Class.new(Ltr::DatasetAggregation::DatasetEnricher) do
      def fetch_features(_unique_doc_ids)
        Rover::DataFrame.new({ "doc_id" => ["doc-a", "doc-b"], "brand" => ["acme", 1.5] })
      end
    end)

    Ltr::DatasetAggregation::DatasetPipeline.call(config)

    expect(Ltr::Features::TransformStore.read_dataset(config)["one_hot_columns"]).to eq(["brand_acme", "brand_1.5"])
  end
end
