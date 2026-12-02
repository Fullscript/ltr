# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Optimize::OptimizeFeatures do
  let(:sample_dataframe) do
    Rover::DataFrame.new(
      qid: [1, 1, 1, 2, 2, 2, 3, 3, 3, 4, 4, 4],
      feature1: [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1.0, 1.1, 1.2],
      feature2: [1.2, 1.1, 1.0, 0.9, 0.8, 0.7, 0.6, 0.5, 0.4, 0.3, 0.2, 0.1],
      feature3: [2.1, 2.2, 2.3, 2.4, 2.5, 2.6, 2.7, 2.8, 2.9, 3.0, 3.1, 3.2],
      feature4: [3.1, 3.2, 3.3, 3.4, 3.5, 3.6, 3.7, 3.8, 3.9, 4.0, 4.1, 4.2],
      label: [0, 1, 0, 0, 1, 0, 1, 0, 0, 0, 2, 0],
      split: %w[train train train train train train val val val test test test]
    )
  end

  let(:dataset) { Ltr::Optimize::OptimizationDataset.new(sample_dataframe, base_config) }

  let(:base_config) do
    instance_double(
      Ltr::ConfigLoader,
      seed: 1967,
      nthread: 4,
      metric_to_optimize: "ndcg",
      early_stopping_split: Ltr::Data::Splits::VAL,
      optimization_split: Ltr::Data::Splits::VAL,
      hyperparameters: {
        "learning_rate" => 0.1,
        "n_estimators" => 2,
      },
      optimization: {
        "complexity_penalty" => 0.01,
        "search_time_features" => %w[feature1 feature2],
        "feature_store_features" => %w[feature3 feature4],
        "metric_to_optimize" => "ndcg",
        "min_features" => 1,
      },
      evaluation: {
        "metrics" => ["ndcg", "mrr"],
        "min_relevance_grade" => 1,
      },
      feature_engineering: []
    )
  end

  let(:dtrain_mock) { instance_double(XGBoost::DMatrix) }
  let(:dtest_mock) { instance_double(XGBoost::DMatrix) }
  let(:model_mock) { instance_double(XGBoost::Booster) }

  before do
    allow(XGBoost::DMatrix).to receive(:new).and_return(dtrain_mock, dtest_mock)
    allow(dtrain_mock).to receive(:group=)
    allow(dtest_mock).to receive(:group=)
    allow(Ltr::Train::XgbTrainer).to receive(:train_model).and_return(model_mock)
    allow(Ltr::Train::XgbEvaluator).to receive(:evaluate_model).and_return({
      "ndcg" => 0.85,
      "mrr" => 0.75,
    })
  end

  describe "#call" do
    context "with valid inputs" do
      it "performs feature optimization and returns optimized feature list" do
        allow($stdout).to receive(:puts)

        result = Ltr::Optimize::OptimizeFeatures.call(dataset, base_config)

        expect(result).to be_a(Hash)
        expect(result).to have_key(:search_time_features)
        expect(result).to have_key(:feature_store_features)
        expect(result[:search_time_features]).to be_an(Array)
        expect(result[:feature_store_features]).to be_an(Array)
        total_features = result[:search_time_features] + result[:feature_store_features]
        expect(total_features.size).to be >= base_config.optimization.dig("min_features")
        all_config_features = (base_config.optimization.dig("features") || []) + (base_config.optimization.dig("feature_store_features") || [])
        expect(total_features.size).to be <= all_config_features.size
      end

      it "scores each trial on metric_to_optimize alone" do
        allow($stdout).to receive(:puts)
        metrics_lists = []
        allow(Ltr::Train::EvaluationCache).to receive(:new).and_wrap_original do |original, *args, **kwargs|
          metrics_lists << kwargs[:metrics_list]
          original.call(*args, **kwargs)
        end

        Ltr::Optimize::OptimizeFeatures.call(dataset, base_config)

        expect(metrics_lists).to eq([["ndcg"]])
      end

      it "silences training output without changing the config hyperparameters" do
        allow($stdout).to receive(:puts)
        config_hyperparameters = { "learning_rate" => 0.1, "n_estimators" => 2, "verbose_eval" => 10 }
        allow(base_config).to receive(:hyperparameters).and_return(config_hyperparameters)

        Ltr::Optimize::OptimizeFeatures.call(dataset, base_config)

        expect(config_hyperparameters).to eq("learning_rate" => 0.1, "n_estimators" => 2, "verbose_eval" => 10)
        expect(Ltr::Train::XgbTrainer).to have_received(:train_model)
          .with(dtrain_mock, dtest_mock, hash_including(verbose_eval: false), seed: 1967, nthread: 4).at_least(:once)
      end

      it "passes the configured nthread to every training" do
        allow($stdout).to receive(:puts)

        Ltr::Optimize::OptimizeFeatures.call(dataset, base_config)

        expect(Ltr::Train::XgbTrainer).to have_received(:train_model)
          .with(dtrain_mock, dtest_mock, anything, seed: 1967, nthread: 4).at_least(:once)
      end

      it "early stops and scores feature subsets on the val split, never reading test" do
        allow($stdout).to receive(:puts)
        allow(Ltr.config.logger).to receive(:info)
        allow(Ltr::Train::EvaluationCache).to receive(:new).and_call_original
        allow(Ltr::Data::Dataframe).to receive(:sorted_split).and_call_original

        Ltr::Optimize::OptimizeFeatures.call(dataset, base_config)

        expect(Ltr::Train::EvaluationCache).to have_received(:new).with(
          sample_dataframe, hash_including(split: "val")
        ).once
        expect(Ltr::Data::Dataframe).to have_received(:sorted_split).with(sample_dataframe, "train")
        expect(Ltr::Data::Dataframe).to have_received(:sorted_split).with(sample_dataframe, "val")
        expect(Ltr::Data::Dataframe).not_to have_received(:sorted_split).with(sample_dataframe, "test")
        expect(Ltr.config.logger).to have_received(:info).with("Scoring feature subsets on the 'val' split")
      end

      it "runs the configured feature selection strategy" do
        allow(base_config).to receive(:optimization).and_return(
          base_config.optimization.merge("feature_selection" => { "strategy" => "importance_ranked" })
        )
        allow(model_mock).to receive(:score).and_return({ "feature1" => 3.0, "feature2" => 2.0, "feature3" => 1.0 })

        result = Ltr::Optimize::OptimizeFeatures.call(dataset, base_config)

        expect(model_mock).to have_received(:score).with(importance_type: "total_gain")
        expect(result[:search_time_features] + result[:feature_store_features]).not_to include("feature4")
      end

      it "logs both penalized and raw scores in the initial output" do
        allow(Ltr.config.logger).to receive(:info)

        Ltr::Optimize::OptimizeFeatures.call(dataset, base_config)

        expect(Ltr.config.logger).to have_received(:info).with(/Initial score with all features - Penalized score: \d+\.\d+, Raw score: \d+\.\d+/)
      end

      it "logs both penalized and raw scores in the final output" do
        allow(Ltr.config.logger).to receive(:info)

        Ltr::Optimize::OptimizeFeatures.call(dataset, base_config)

        expect(Ltr.config.logger).to have_received(:info).with(/Final feature set:/)
        expect(Ltr.config.logger).to have_received(:info).with(/Feature count: \d+, Penalized score: \d+\.\d+, Raw score: \d+\.\d+/)
      end
    end

    context "with feature engineering configured" do
      let(:engineered_dataframe) do
        Rover::DataFrame.new(
          qid: [1, 1, 1, 2, 2, 2, 3, 3, 3],
          bm25_name: [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9],
          bm25_name_rank: [3, 2, 1, 3, 2, 1, 3, 2, 1],
          feature3: [2.1, 2.2, 2.3, 2.4, 2.5, 2.6, 2.7, 2.8, 2.9],
          label: [0, 1, 0, 0, 1, 0, 1, 0, 0],
          split: %w[train train train train train train val val val]
        )
      end

      let(:engineered_config) do
        instance_double(
          Ltr::ConfigLoader,
          seed: 1967,
          nthread: 4,
          metric_to_optimize: "ndcg",
          early_stopping_split: Ltr::Data::Splits::VAL,
          optimization_split: Ltr::Data::Splits::VAL,
          hyperparameters: base_config.hyperparameters,
          optimization: base_config.optimization.merge(
            "complexity_penalty" => 0,
            "search_time_features" => %w[bm25_name],
            "feature_store_features" => %w[feature3]
          ),
          evaluation: base_config.evaluation,
          feature_engineering: ["rank"]
        )
      end

      it "optimizes the derived features and reports them with the search time features" do
        engineered_dataset = Ltr::Optimize::OptimizationDataset.new(engineered_dataframe, engineered_config)

        result = Ltr::Optimize::OptimizeFeatures.call(engineered_dataset, engineered_config)

        expect(result).to eq(
          search_time_features: %w[bm25_name bm25_name_rank],
          feature_store_features: %w[feature3]
        )
        expect(Ltr::Train::XgbEvaluator).to have_received(:evaluate_model).with(
          model_mock, engineered_dataframe, %w[bm25_name bm25_name_rank feature3], engineered_config,
          evaluation_cache: kind_of(Ltr::Train::EvaluationCache)
        ).at_least(:once)
      end

      it "counts the derived features towards min_features" do
        engineered_config.optimization["min_features"] = 2
        engineered_dataset = Ltr::Optimize::OptimizationDataset.new(engineered_dataframe, engineered_config)

        expect { Ltr::Optimize::OptimizeFeatures.call(engineered_dataset, engineered_config) }.not_to raise_error
      end
    end

    context "with progressive feature removal simulation" do
      it "progressively removes features when improvements are found" do
        call_count = 0
        allow(Ltr::Train::XgbEvaluator).to receive(:evaluate_model) do
          call_count += 1
          { "ndcg" => 0.8 + (call_count * 0.01) }
        end
        allow($stdout).to receive(:puts)

        result = Ltr::Optimize::OptimizeFeatures.call(dataset, base_config)

        expect(result).to be_a(Hash)
        total_optimized = result[:search_time_features].size + result[:feature_store_features].size
        total_config_features = (base_config.optimization.dig("search_time_features") || []).size + (base_config.optimization.dig("feature_store_features") || []).size
        expect(total_optimized).to be < total_config_features
        expect(Ltr::Train::XgbEvaluator).to have_received(:evaluate_model).at_least(2).times
      end
    end

    context "with dataframe split caching" do
      it "caches train/test splits to avoid redundant processing" do
        allow($stdout).to receive(:puts)
        allow(Ltr.config.logger).to receive(:info)
        allow(Ltr.config.logger).to receive(:warn)

        optimizer = Ltr::Optimize::OptimizeFeatures.new(dataset, base_config)

        allow(Ltr::Train::EvaluationCache).to receive(:for_metric).and_call_original

        optimizer.call

        expect(XGBoost::DMatrix).to have_received(:new).exactly(20).times

        expect(Ltr::Train::EvaluationCache).to have_received(:for_metric).once
      end
    end

    context "with features are missing from dataframe" do
      it "handles missing features gracefully and continues optimization" do
        missing_feature_config = instance_double(
          Ltr::ConfigLoader,
          seed: 1967,
          nthread: 4,
          metric_to_optimize: "ndcg",
          early_stopping_split: Ltr::Data::Splits::VAL,
          optimization_split: Ltr::Data::Splits::VAL,
          hyperparameters: base_config.hyperparameters,
          optimization: base_config.optimization.merge(
            "search_time_features" => %w[feature1 feature2 missing_feature],
            "feature_store_features" => %w[feature3 feature4]
          ),
          evaluation: base_config.evaluation,
          feature_engineering: []
        )
        allow(Ltr.config.logger).to receive(:warn)

        result = Ltr::Optimize::OptimizeFeatures.call(dataset, missing_feature_config)

        expect(result).to be_a(Hash)
        all_optimized_features = result[:search_time_features] + result[:feature_store_features]
        expect(all_optimized_features).not_to include("missing_feature")
        expect(Ltr.config.logger).to have_received(:warn).with(/The following features are not in the dataframe/)
      end
    end

    context "when optimization finds no improvements" do
      it "stops optimization early when no improvements are found" do
        call_count = 0
        allow(Ltr::Train::XgbEvaluator).to receive(:evaluate_model) do
          call_count += 1
          case call_count
          when 1
            { "ndcg" => 0.85 }
          else
            { "ndcg" => 0.80 }
          end
        end
        allow(Ltr.config.logger).to receive(:info)

        result = Ltr::Optimize::OptimizeFeatures.call(dataset, base_config)

        expect(result).to be_a(Hash)
        expect(Ltr.config.logger).to have_received(:info).with(/No further improvements found. Stopping feature removal./)
      end
    end

    context "with invalid dataframe" do
      it "raises ArgumentError when handed something other than a dataset" do
        expect {
          Ltr::Optimize::OptimizeFeatures.call(sample_dataframe, base_config)
        }.to raise_error(ArgumentError, "dataset must be an OptimizationDataset")
      end
    end

    context "with invalid hyperparameters" do
      it "raises ArgumentError when hyperparameters is not a hash" do
        invalid_config = instance_double(
          Ltr::ConfigLoader,
          seed: 1967,
          nthread: 4,
          metric_to_optimize: "ndcg",
          hyperparameters: "not_a_hash",
          optimization: base_config.optimization
        )

        expect {
          Ltr::Optimize::OptimizeFeatures.call(dataset, invalid_config)
        }.to raise_error(ArgumentError, "hyperparameters must be a hash")
      end
    end

    context "with invalid features" do
      it "raises ArgumentError when search_time_features is not an array" do
        invalid_config = instance_double(
          Ltr::ConfigLoader,
          seed: 1967,
          nthread: 4,
          metric_to_optimize: "ndcg",
          hyperparameters: base_config.hyperparameters,
          optimization: base_config.optimization.merge("search_time_features" => "not_an_array")
        )

        expect {
          Ltr::Optimize::OptimizeFeatures.call(dataset, invalid_config)
        }.to raise_error(ArgumentError, "search_time_features must be an array of strings")
      end

      it "raises ArgumentError when search_time_features contains non-strings" do
        invalid_config = instance_double(
          Ltr::ConfigLoader,
          seed: 1967,
          nthread: 4,
          metric_to_optimize: "ndcg",
          hyperparameters: base_config.hyperparameters,
          optimization: base_config.optimization.merge("search_time_features" => ["feature1", 123])
        )

        expect {
          Ltr::Optimize::OptimizeFeatures.call(dataset, invalid_config)
        }.to raise_error(ArgumentError, "search_time_features must be an array of strings")
      end

      it "raises ArgumentError when feature_store_features is not an array" do
        invalid_config = instance_double(
          Ltr::ConfigLoader,
          seed: 1967,
          nthread: 4,
          metric_to_optimize: "ndcg",
          hyperparameters: base_config.hyperparameters,
          optimization: base_config.optimization.merge("feature_store_features" => "not_an_array")
        )

        expect {
          Ltr::Optimize::OptimizeFeatures.call(dataset, invalid_config)
        }.to raise_error(ArgumentError, "feature_store_features must be an array of strings")
      end

      it "raises ArgumentError when feature_store_features contains non-strings" do
        invalid_config = instance_double(
          Ltr::ConfigLoader,
          seed: 1967,
          nthread: 4,
          metric_to_optimize: "ndcg",
          hyperparameters: base_config.hyperparameters,
          optimization: base_config.optimization.merge("feature_store_features" => ["feature1", 123])
        )

        expect {
          Ltr::Optimize::OptimizeFeatures.call(dataset, invalid_config)
        }.to raise_error(ArgumentError, "feature_store_features must be an array of strings")
      end

      it "raises ArgumentError when features size is not larger than min_features" do
        invalid_config = instance_double(
          Ltr::ConfigLoader,
          seed: 1967,
          nthread: 4,
          metric_to_optimize: "ndcg",
          hyperparameters: base_config.hyperparameters,
          optimization: base_config.optimization.merge(
            "search_time_features" => ["feature1"],
            "feature_store_features" => ["feature2"],
            "min_features" => 3
          ),
          feature_engineering: []
        )

        expect {
          Ltr::Optimize::OptimizeFeatures.call(dataset, invalid_config)
        }.to raise_error(ArgumentError, "total features must be larger than min_features")
      end
    end

    context "with missing metric_to_optimize" do
      it "raises ArgumentError when metric_to_optimize is nil" do
        invalid_config = instance_double(
          Ltr::ConfigLoader,
          seed: 1967,
          nthread: 4,
          metric_to_optimize: nil,
          hyperparameters: base_config.hyperparameters,
          optimization: base_config.optimization.merge("metric_to_optimize" => nil),
          feature_engineering: []
        )

        expect {
          Ltr::Optimize::OptimizeFeatures.call(dataset, invalid_config)
        }.to raise_error(ArgumentError, "metric_to_optimize must be specified")
      end

      it "raises ArgumentError when metric_to_optimize is empty" do
        invalid_config = instance_double(
          Ltr::ConfigLoader,
          seed: 1967,
          nthread: 4,
          metric_to_optimize: "",
          hyperparameters: base_config.hyperparameters,
          optimization: base_config.optimization.merge("metric_to_optimize" => ""),
          feature_engineering: []
        )

        expect {
          Ltr::Optimize::OptimizeFeatures.call(dataset, invalid_config)
        }.to raise_error(ArgumentError, "metric_to_optimize must be specified")
      end
    end
  end
end
