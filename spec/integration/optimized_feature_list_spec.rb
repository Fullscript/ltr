# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Training on the feature list that optimize picked" do
  let(:tmp_dir) { Pathname.new(Dir.mktmpdir("ltr-optimized-feature-list")) }
  let(:config_path) { tmp_dir.join("ltr_optimized_feature_list_config.yml") }
  let(:dataframe) do
    Rover::DataFrame.new(
      qid: [1, 1, 2, 2, 3, 3],
      bm25_name: [0.1, 0.2, 0.3, 0.4, 0.5, 0.6],
      bm25_name_rank: [2, 1, 2, 1, 1, 2],
      bm25_name_relative_score: [0.5, 1.0, 0.75, 1.0, 1.0, 0.8],
      view_count: [3, 9, 4, 8, 7, 1],
      label: [0, 1, 0, 1, 1, 0],
      split: %w[train train val val test test]
    )
  end
  let(:chosen_features) { { search_time_features: %w[bm25_name bm25_name_rank], feature_store_features: %w[view_count] } }

  before do
    File.write(config_path, <<~YAML)
      model:
        hyperparameters:
          max_depth: 6

      search_time_features:
        - bm25_name

      feature_engineering:
        - rank
        - relative_score

      feature_store:
        features:
          - view_count

      ssm:
        enabled: false
    YAML
    allow(Ltr::Data::DatasetLoader).to receive(:load).and_return(dataframe)
    allow(Ltr::Optimize::OptimizeFeatures).to receive(:call).and_return(chosen_features)
    allow(Ltr::Optimize::OptimizeHyperparameters).to receive(:call).and_return({ "objective" => "rank:ndcg", "max_depth" => 4, "n_estimators" => 3 })
    allow(Ltr.config.logger).to receive(:info)
    allow(Ltr.config.logger).to receive(:warn)
  end

  after { FileUtils.rm_rf(tmp_dir) }

  it "trains ltr:train on exactly the chosen features, in order, once the config is loaded again" do
    Ltr::Optimize::OptimizePipeline.call(Ltr::ConfigLoader.new(base_config_path: config_path.to_s, validate: false))

    reloaded = Ltr::ConfigLoader.new(base_config_path: config_path.to_s, validate: false)
    booster = Ltr::Train::XgbTrainer.call(reloaded, df: dataframe)

    expect(booster.feature_names).to eq(%w[bm25_name bm25_name_rank view_count])
  end

  it "does not warn about a stale list right after optimize wrote the config" do
    Ltr::Optimize::OptimizePipeline.call(Ltr::ConfigLoader.new(base_config_path: config_path.to_s, validate: false))
    Ltr::ConfigLoader.new(base_config_path: config_path.to_s, validate: false)

    expect(Ltr.config.logger).not_to have_received(:warn)
  end

  it "keeps the chosen list when optimize runs a second time" do
    2.times do
      Ltr::Optimize::OptimizePipeline.call(Ltr::ConfigLoader.new(base_config_path: config_path.to_s, validate: false))
    end

    reloaded = Ltr::ConfigLoader.new(base_config_path: config_path.to_s, validate: false)

    expect(reloaded.all_features).to eq(%w[bm25_name bm25_name_rank view_count])
  end
end
