# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Feature transforms at training and at serving" do
  include_context "tmp_file_helper"

  let(:training_rows) do
    [
      { bm25_title: 3.0, view_count: 4.0, click_count: 9.0, purchase_count: 1.0 },
      { bm25_title: 7.0, view_count: 10.0, click_count: 16.0, purchase_count: 3.0 },
      { bm25_title: 0.0, view_count: 22.0, click_count: 25.0, purchase_count: 8.0 },
    ]
  end
  let(:feature_names) { %w[bm25_title view_count click_count purchase_count] }
  let(:transformer) do
    config = instance_double(
      Ltr::ConfigLoader,
      all_features: feature_names,
      feature_transformations: {
        "log1p" => %w[bm25_title purchase_count],
        "sqrt" => %w[click_count],
        "z_score" => %w[view_count purchase_count],
      }
    )
    allow(Ltr.config).to receive(:logger).and_return(instance_double(Logger, info: nil, warn: nil))
    Ltr::Features::FeatureTransformer.new(Ltr::Data::RowStore.from_rows(training_rows), config: config)
  end
  let(:trained) { transformer.call.to_a }
  let(:raw_request_rows) { training_rows }

  def request_items
    raw_request_rows.each_with_index.map do |row, index|
      { "id" => "doc_#{index}", "fields" => row.map { |name, value| { "name" => name.to_s, "value" => value } } }
    end
  end

  def expected_matrix
    trained.map do |row|
      feature_names.map { |name| be_within(1e-9).of(row.fetch(name.to_sym)) }
    end
  end

  describe "LocalReranker" do
    let(:model_attributes) { {} }
    let(:model) do
      instance_double(XGBoost::Booster, predict: [0.3, 0.2, 0.1], feature_names: feature_names).tap do |booster|
        allow(booster).to receive(:attr) { |key| model_attributes[key] }
      end
    end
    let(:config) do
      instance_double(
        Ltr::ConfigLoader,
        local_deploy_enabled?: true,
        local_deploy_path: "models/model.ubj"
      )
    end
    let(:captured) { [] }

    before do
      allow(XGBoost::Booster).to receive(:new).and_return(model)
      allow(XGBoost::DMatrix).to receive(:new) { |matrix| captured << matrix }
      Ltr::Inference::LocalReranker.reset!
    end

    it "gives the model the same values that training produced" do
      trained
      model_attributes[:feature_transforms] = JSON.generate(transformer.steps)

      Ltr::Inference::LocalReranker.call(request_items, config)

      expect(captured).to match([expected_matrix])
    end

    it "reads the steps once per loaded model, not on every call" do
      trained
      model_attributes[:feature_transforms] = JSON.generate(transformer.steps)
      allow(Ltr::Features::TransformStore).to receive(:read_model_steps).and_call_original

      2.times { Ltr::Inference::LocalReranker.call(request_items, config) }

      expect(Ltr::Features::TransformStore).to have_received(:read_model_steps).with(model).once
    end

    it "keeps the steps it loaded with the model until reset!" do
      trained
      model_attributes[:feature_transforms] = JSON.generate(transformer.steps)
      Ltr::Inference::LocalReranker.call(request_items, config)
      model_attributes[:feature_transforms] = "[]"

      Ltr::Inference::LocalReranker.call(request_items, config)
      expect(captured.last).to eq(captured.first)

      Ltr::Inference::LocalReranker.reset!
      Ltr::Inference::LocalReranker.call(request_items, config)
      expect(captured.last).not_to eq(captured.first)
    end

    it "gives the model the raw values when the model has no transform steps" do
      Ltr::Inference::LocalReranker.call(request_items, config)

      expect(captured.first).to eq(training_rows.map { |row| feature_names.map { |name| row[name.to_sym] } })
    end
  end

  describe "a one-hot column the request omits" do
    let(:context) { Ltr::DatasetAggregation::DatasetBuilder::Context.new(config, **context_options) }
    let(:context_options) do
      {
        query_id_field: "query_id", doc_id_field: "product_id", hit_ids_field: "hit_ids", split_ratios: [1.0], should_shuffle_data: false,
        random_seed: 1, additional_qid_fields: [], cascade_actions: [], conversion_rate_targets: [], min_documents_per_query: 1
      }
    end
    let(:config) do
      instance_double(
        Ltr::ConfigLoader,
        all_features: ["brand_acme", "brand_other", "view_count"],
        feature_transformations: { "z_score" => ["brand_acme"] },
        feature_store_features: [],
        local_deploy_enabled?: true,
        local_deploy_path: "models/model.ubj"
      )
    end
    let(:dataset) do
      Ltr::Data::RowStore.from_rows([
        { qid: 1, product_id: "a", brand: "acme", view_count: 3 },
        { qid: 1, product_id: "b", brand: "other", view_count: 5 },
      ])
    end
    let(:model_attributes) { {} }
    let(:model) do
      instance_double(XGBoost::Booster, predict: [0.3, 0.2], feature_names: ["brand_acme", "brand_other", "view_count"]).tap do |booster|
        allow(booster).to receive(:attr) { |key| model_attributes[key] }
      end
    end
    let(:captured) { [] }

    before do
      allow(Ltr.config).to receive(:logger).and_return(instance_double(Logger, info: nil, warn: nil))
      allow(XGBoost::Booster).to receive(:new).and_return(model)
      allow(XGBoost::DMatrix).to receive(:new) { |matrix| captured << matrix }
      Ltr::Inference::LocalReranker.reset!
    end

    it "gives the model the value that training gave the flag for a row where it is 0" do
      Ltr::Features::FeatureEncoder.new(context).call(dataset)
      transformer = Ltr::Features::FeatureTransformer.new(dataset, config: config)
      transformer.call
      model_attributes[:feature_transforms] = JSON.generate(transformer.steps)
      model_attributes[:one_hot_columns] = JSON.generate(context.one_hot_columns)
      trained_row = dataset.to_a.find { |row| row[:product_id] == "b" }
      other_item = { "id" => "b", "fields" => [{ "name" => "brand_other", "value" => 1 }, { "name" => "view_count", "value" => 5 }] }

      Ltr::Inference::LocalReranker.call([other_item], config)

      expect(trained_row[:brand_acme]).to eq(-1.0)
      expect(captured.first).to eq([[trained_row[:brand_acme], 1, 5.0]])
    end
  end
end
