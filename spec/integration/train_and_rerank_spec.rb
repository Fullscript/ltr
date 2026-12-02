# frozen_string_literal: true

require "spec_helper"

RSpec.describe "LTR train and rerank integration" do
  include_context "tmp_file_helper"

  let!(:dataset_file) { write_temp_csv(dataset_rows) }
  let!(:model_file) { Tempfile.new(["model", ".ubj"]).tap(&:close) }
  let(:dataset_path) { dataset_file.path }
  let(:model_path) { model_file.path }

  let(:dataset_rows) do
    [
      { qid: 1, feature1: 0.1, feature2: 1.0, label: 0, split: "train" },
      { qid: 1, feature1: 0.9, feature2: 1.5, label: 1, split: "train" },
      { qid: 1, feature1: 0.2, feature2: 0.5, label: 0, split: "train" },
      { qid: 2, feature1: 0.8, feature2: 1.2, label: 1, split: "train" },
      { qid: 2, feature1: 0.3, feature2: 0.7, label: 0, split: "train" },
      { qid: 2, feature1: 0.4, feature2: 0.9, label: 0, split: "train" },
      { qid: 3, feature1: 0.7, feature2: 1.1, label: 1, split: "test" },
      { qid: 3, feature1: 0.2, feature2: 0.6, label: 0, split: "test" },
      { qid: 3, feature1: 0.1, feature2: 0.4, label: 0, split: "test" },
    ]
  end

  let(:config_hash) do
    {
      "seed" => 1,
      "model" => {
        "name" => "integration-test",
        "hyperparameters" => {
          "objective" => "rank:ndcg",
          "eval_metric" => "ndcg",
          "n_estimators" => 5,
          "learning_rate" => 0.3,
          "max_depth" => 3,
          "verbose_eval" => false,
        },
      },
      "training" => { "modelling_dataset_path" => dataset_path },
      "deploy" => { "local" => true, "local_path" => model_path, "metric" => "ndcg", "minimum_metric_value" => 0.0 },
      "search_time_features" => %w[feature1 feature2],
      "evaluation" => { "metrics" => ["ndcg"], "min_relevance_grade" => 1 },
    }
  end

  let(:config) do
    file = write_temp_yaml(config_hash)
    Ltr::ConfigLoader.new(base_config_path: file.path, validate: false)
  end

  let(:items) do
    [
      {
        "id" => "doc-a",
        "fields" => [
          { "name" => "feature1", "value" => 0.9 },
          { "name" => "feature2", "value" => 1.5 },
        ],
      },
      {
        "id" => "doc-b",
        "fields" => [
          { "name" => "feature1", "value" => 0.2 },
          { "name" => "feature2", "value" => 0.5 },
        ],
      },
    ]
  end

  after do
    Ltr::Inference::LocalReranker.reset!
    File.delete(model_path) if File.exist?(model_path)
    Ltr::Features::TransformStore.delete_dataset(config)
  end

  def write_temp_yaml(content)
    file = Tempfile.new(["config", ".yml"])
    file.write(content.to_yaml)
    file.rewind
    file
  end

  def write_temp_csv(rows)
    file = Tempfile.new(["integration_dataset", ".csv"])
    headers = rows.first.keys
    file.write("#{headers.join(",")}\n")
    rows.each do |row|
      file.write(headers.map { |header| row[header] }.join(","))
      file.write("\n")
    end
    file.rewind
    file
  end

  it "trains a model, evaluates it, and reranks items locally" do
    booster = Ltr::Train::XgbTrainer.call(config)
    Ltr::Features::TransformStore.write_dataset(config, [], [])
    Ltr::Deploy::LocalDeployer.call(config: config, booster: booster)

    metrics = Ltr::Train::XgbEvaluator.call(config, booster)
    expect(metrics).to include("ndcg")

    result = Ltr::Inference::LocalReranker.call(items, config)
    expect(result["items"].length).to eq(2)
    expect(result["items"].first["score"]).to be_a(Float)
    expect(result["items"].first["score"]).to be >= result["items"].last["score"]
  end

  context "when the feature store is included in the deployment" do
    let(:dataset_rows) do
      [
        { qid: 1, doc_id: "doc-a", feature1: 0.9, feature2: 1.5, label: 1, split: "train" },
        { qid: 1, doc_id: "doc-b", feature1: 0.2, feature2: 0.5, label: 0, split: "train" },
        { qid: 1, doc_id: "doc-c", feature1: 0.1, feature2: 1.0, label: 0, split: "train" },
        { qid: 2, doc_id: "doc-a", feature1: 0.8, feature2: 1.5, label: 1, split: "train" },
        { qid: 2, doc_id: "doc-b", feature1: 0.3, feature2: 0.5, label: 0, split: "train" },
        { qid: 2, doc_id: "doc-c", feature1: 0.4, feature2: 1.0, label: 0, split: "train" },
        { qid: 3, doc_id: "doc-a", feature1: 0.7, feature2: 1.5, label: 1, split: "test" },
        { qid: 3, doc_id: "doc-b", feature1: 0.2, feature2: 0.5, label: 0, split: "test" },
        { qid: 3, doc_id: "doc-c", feature1: 0.1, feature2: 1.0, label: 0, split: "test" },
      ]
    end

    let(:config_hash) do
      super().merge(
        "search_time_features" => %w[feature1],
        "feature_store" => { "features" => %w[feature2], "include_in_deployment" => true }
      )
    end

    it "reranks items that leave the store feature out with the value saved in the model file" do
      booster = Ltr::Train::XgbTrainer.call(config)
      Ltr::Features::TransformStore.write_dataset(config, [], [])
      Ltr::Deploy::LocalDeployer.call(config: config, booster: booster)
      store_items = items.map { |item| item.merge("fields" => item["fields"].select { |field| field["name"] == "feature1" }) }

      from_store = Ltr::Inference::LocalReranker.call(store_items, config)
      from_request = Ltr::Inference::LocalReranker.call(items, config)

      expect(from_store["items"]).to eq(from_request["items"])
    end
  end
end
