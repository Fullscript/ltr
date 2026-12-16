# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Optimize::OptimizeHyperparameters do
  let(:sample_dataframe) do
    Rover::DataFrame.new(
      {
        feature1: [1.0, 2.0, 3.0, 4.0, 5.0, 6.0],
        feature2: [0.5, 1.5, 2.5, 3.5, 4.5, 5.5],
        relevance: [0, 1, 2, 1, 0, 2],
        qid: [1, 1, 2, 2, 3, 3],
        split: ["train", "train", "val", "val", "test", "test"],
      }
    )
  end

  let(:dataset) { Ltr::Optimize::OptimizationDataset.new(sample_dataframe, base_config) }

  let(:base_config) do
    OpenStruct.new(
      seed: 7,
      hyperparameters: {
        objective: "rank:ndcg",
        eval_metric: "ndcg@10",
      },
      early_stopping_split: Ltr::Data::Splits::VAL,
      optimization_split: Ltr::Data::Splits::VAL,
      all_features: ["feature1", "feature2"],
      metric_to_optimize: "ndcg@10",
      evaluation: {
        "metrics" => ["ndcg@10"],
        "min_relevance_grade" => 1,
      },
      optimization: {
        "hyperparameter_search_space" => {
          "learning_rate" => { "min" => 0.01, "max" => 0.3 },
          "max_depth" => { "min" => 3, "max" => 10 },
          "n_estimators" => { "min" => 50, "max" => 200 },
        },
        "metric_to_optimize" => "ndcg@10",
        "iterations" => 20,
        "n_init" => 3,
        "random_seed" => 42,
        "bayesian_optimizer" => {
          "candidates_per_iteration" => 10,
        },
      }
    )
  end

  describe ".optimizer_options" do
    it "reads iterations and n_init from the optimization keys" do
      optimization = {
        "n_init" => 3,
        "iterations" => 20,
        "random_seed" => 42,
        "bayesian_optimizer" => { "n_init" => 7, "iterations" => 9, "seed" => 1, "candidates_per_iteration" => 10 },
      }

      expect(described_class.optimizer_options(optimization)).to eq(
        iterations: 20,
        n_init: 3,
        candidates_per_iteration: 10
      )
    end

    it "drops bayesian_optimizer keys that are not optimizer options and keeps the ones that are" do
      optimization = { "bayesian_optimizer" => { "kernel_scale" => 0.3, "early_stopping_patience" => 3, "ei_xi" => 0.2 } }

      expect(described_class.optimizer_options(optimization)).to eq(
        iterations: 50,
        n_init: 5,
        early_stopping_patience: 3,
        ei_xi: 0.2
      )
    end
  end

  describe "#initialize" do
    it "rejects an empty feature set" do
      expect { described_class.new(dataset, base_config, features: []) }
        .to raise_error(ArgumentError, /features must not be empty/)
    end
  end

  describe "#call" do
    subject(:optimizer) { described_class.new(dataset, base_config, features: base_config.all_features) }

    before do
      allow(Ltr::Optimize::BayesianOptimizer).to receive(:call).and_return(
        {
          best_parameters: { learning_rate: 0.15, max_depth: 6, n_estimators: 100 },
          best_value: -0.85,
        }
      )

      dtrain_mock = instance_double(XGBoost::DMatrix, num_row: 80)
      dtest_mock = instance_double(XGBoost::DMatrix, num_row: 20)
      allow(Ltr::Data::Dataframe).to receive(:dmatrix_from_sorted).and_return(dtrain_mock, dtest_mock)
      allow(Ltr::Train::XgbTrainer).to receive(:train_model).and_return(instance_double(Object, "Model"))
      allow(Ltr::Train::XgbEvaluator).to receive(:evaluate_model).and_return({ "ndcg@10" => 0.85 })

      allow($stdout).to receive(:puts)
    end

    def run_captured_objective(sampled_parameters)
      objective = nil
      allow(Ltr::Optimize::BayesianOptimizer).to receive(:call) do |**options|
        objective = options[:objective]
        { best_parameters: { learning_rate: 0.15 }, best_value: -0.85 }
      end
      described_class.new(dataset, base_config, features: base_config.all_features).call
      objective.call(sampled_parameters)
    end

    it "returns optimized hyperparameters" do
      result = optimizer.call

      expected_result = {
        objective: "rank:ndcg",
        eval_metric: "ndcg@10",
        learning_rate: 0.15,
        max_depth: 6,
        n_estimators: 100,
      }

      expect(result).to eq(expected_result)
    end

    it "early stops and scores trials on the val split, never reading test" do
      allow(Ltr::Train::EvaluationCache).to receive(:new).and_call_original
      allow(Ltr::Data::Dataframe).to receive(:sorted_split).and_call_original

      optimizer.call

      expect(Ltr::Data::Dataframe).to have_received(:sorted_split).with(sample_dataframe, "train")
      expect(Ltr::Data::Dataframe).to have_received(:sorted_split).with(sample_dataframe, "val")
      expect(Ltr::Data::Dataframe).not_to have_received(:sorted_split).with(sample_dataframe, "test")
      expect(Ltr::Train::EvaluationCache).to have_received(:new).with(
        sample_dataframe, hash_including(split: "val")
      )
    end

    it "calls BayesianOptimizer with correct parameters" do
      optimizer.call

      expect(Ltr::Optimize::BayesianOptimizer).to have_received(:call).with(
        objective: kind_of(Proc),
        param_space: {
          "learning_rate" => { min: 0.01, max: 0.3 },
          "max_depth" => { min: 3, max: 10 },
          "n_estimators" => { min: 50, max: 200 },
        },
        iterations: 20,
        n_init: 3,
        seed: 7,
        candidates_per_iteration: 10
      )
    end

    it "scores each sampled candidate as the negated metric, over the base hyperparameters" do
      objective = nil
      allow(Ltr::Optimize::BayesianOptimizer).to receive(:call) do |**options|
        objective = options[:objective]
        { best_parameters: { learning_rate: 0.15 }, best_value: -0.85 }
      end
      allow(Ltr::Train::EvaluationCache).to receive(:new).and_return(
        instance_double(Ltr::Train::EvaluationCache, evaluate_metric: 0.85)
      )

      described_class.new(dataset, base_config, features: base_config.all_features).call
      score = objective.call({ "learning_rate" => 0.2, "max_depth" => 4 })

      expect(score).to eq(-0.85)
      expect(Ltr::Train::XgbTrainer).to have_received(:train_model).with(
        anything,
        anything,
        { objective: "rank:ndcg", eval_metric: "ndcg@10", learning_rate: 0.2, max_depth: 4, verbose_eval: false },
        seed: 7,
        nthread: nil
      )
    end

    it "silences each search training even when the config sets verbose_eval" do
      base_config.hyperparameters = base_config.hyperparameters.merge(verbose_eval: 10)
      allow(Ltr::Train::EvaluationCache).to receive(:new).and_return(
        instance_double(Ltr::Train::EvaluationCache, evaluate_metric: 0.85)
      )

      run_captured_objective({ "learning_rate" => 0.2 })

      expect(Ltr::Train::XgbTrainer).to have_received(:train_model)
        .with(anything, anything, hash_including(verbose_eval: false), seed: 7, nthread: nil)
    end

    it "keeps the config's own verbose_eval in the returned hyperparameters" do
      base_config.hyperparameters = base_config.hyperparameters.merge(verbose_eval: 10)
      allow(Ltr::Optimize::BayesianOptimizer).to receive(:call).and_return(
        { best_parameters: { "learning_rate" => 0.15 }, best_value: -0.85 }
      )

      result = described_class.new(dataset, base_config, features: base_config.all_features).call

      expect(result).to eq({ objective: "rank:ndcg", eval_metric: "ndcg@10", verbose_eval: 10, learning_rate: 0.15 })
    end

    it "trains its trials on the configured thread count" do
      base_config.nthread = 4
      allow(Ltr::Train::EvaluationCache).to receive(:new).and_return(
        instance_double(Ltr::Train::EvaluationCache, evaluate_metric: 0.85)
      )

      run_captured_objective({ "learning_rate" => 0.2 })

      expect(Ltr::Train::XgbTrainer).to have_received(:train_model)
        .with(anything, anything, hash_including(objective: "rank:ndcg"), seed: 7, nthread: 4)
    end

    it "drops a seed from the base hyperparameters so it is not written back" do
      base_config.hyperparameters = base_config.hyperparameters.merge(seed: 42)
      allow(Ltr::Optimize::BayesianOptimizer).to receive(:call).and_return(
        { best_parameters: { "learning_rate" => 0.15 }, best_value: -0.85 }
      )

      result = described_class.new(dataset, base_config, features: base_config.all_features).call

      expect(result).not_to have_key(:seed)
    end

    it "falls back to the default iterations and n_init, with the config seed" do
      base_config.optimization = {
        "hyperparameter_search_space" => base_config.optimization["hyperparameter_search_space"],
        "metric_to_optimize" => "ndcg@10",
      }

      optimizer.call

      expect(Ltr::Optimize::BayesianOptimizer).to have_received(:call).with(
        objective: kind_of(Proc),
        param_space: kind_of(Hash),
        iterations: 50,
        n_init: 5,
        seed: 7
      )
    end

    it "returns the hyperparameter keys as symbols" do
      base_config.hyperparameters = { "objective" => "rank:ndcg", "eval_metric" => "ndcg@10" }

      expect(optimizer.call.keys).to all(be_a(Symbol))
    end

    it "only tunes the features present in the dataframe" do
      allow(dataset.split_cache).to receive(:dmatrix).and_call_original

      described_class.new(
        dataset, base_config, features: ["feature1", "feature2", "missing_feature", "another_missing"]
      ).call

      expect(dataset.split_cache).to have_received(:dmatrix).with("train", ["feature1", "feature2"])
    end

    it "raises the same ArgumentError as training for a feature name XGBoost rejects" do
      allow(Ltr::Data::Dataframe).to receive(:dmatrix_from_sorted).and_call_original
      sample_dataframe["brand_a[b"] = [1, 0, 1, 0, 1, 0]

      expect { described_class.new(dataset, base_config, features: ["brand_a[b"]).call }
        .to raise_error(ArgumentError, /\[, \] or <.*brand_a\[b/)
    end

    it "tunes the features passed in rather than config.all_features" do
      allow(dataset.split_cache).to receive(:dmatrix).and_call_original

      described_class.new(dataset, base_config, features: ["feature2"]).call

      expect(dataset.split_cache).to have_received(:dmatrix).with("train", ["feature2"])
    end

    it "scores each trial on metric_to_optimize alone" do
      metrics_lists = []
      allow(Ltr::Train::EvaluationCache).to receive(:new).and_wrap_original do |original, *args, **kwargs|
        metrics_lists << kwargs[:metrics_list]
        original.call(*args, **kwargs)
      end

      described_class.new(dataset, base_config, features: base_config.all_features).call

      expect(metrics_lists).to eq([["ndcg@10"]])
    end

    it "builds its DMatrix objects from the dataset's split cache" do
      allow(dataset.split_cache).to receive(:dmatrix).and_call_original

      described_class.new(dataset, base_config, features: base_config.all_features).call

      expect(dataset.split_cache).to have_received(:dmatrix).with("train", ["feature1", "feature2"])
      expect(dataset.split_cache).to have_received(:dmatrix).with("val", ["feature1", "feature2"])
    end

    it "omits null base hyperparameters without SSM" do
      base_config.hyperparameters = { "early_stopping_rounds" => nil, "objective" => "rank:ndcg" }

      result = optimizer.call

      expect(result).to include(objective: "rank:ndcg", learning_rate: 0.15)
      expect(result).not_to have_key(:early_stopping_rounds)
    end
  end

  describe "with non-finite position bias from XGBoost" do
    let(:sample_dataframe) do
      Rover::DataFrame.new(
        qid: [1, 1, 2, 2],
        feature1: [1.0, 0.0, 1.0, 0.0],
        feature2: [0.0, 1.0, 0.0, 1.0],
        label: [1, 0, 1, 0],
        split: %w[train train val val]
      )
    end
    let(:sampled_depths) { [] }

    before do
      base_config.nthread = 1
      base_config.hyperparameters.merge!(
        lambdarank_unbiased: true, early_stopping_rounds: 1, n_estimators: 3, num_parallel_tree: 2
      )
      base_config.optimization.merge!(
        "hyperparameter_search_space" => { "max_depth" => { "min" => 1, "max" => 10 } },
        "n_init" => 1, "iterations" => 2
      )
      allow(Ltr.config.logger).to receive(:warn)
    end

    def train_with_saturated_pair(&reject_trial)
      allow(Ltr::Train::XgbTrainer).to receive(:train_model).and_wrap_original do |train, dtrain, deval, params, **options|
        sampled_depths << params.fetch(:max_depth)
        margin = reject_trial.call(sampled_depths.size) ? 20.0 : 0.0
        dtrain.send(:set_float_info, "base_margin", [margin, 0.0])
        train.call(dtrain, deval, params, **options)
      end
    end

    it "rejects an invalid guided trial without aborting the search" do
      train_with_saturated_pair { |trial| trial == 2 }

      result = described_class.call(dataset, base_config, features: base_config.all_features)

      expect(sampled_depths.uniq.size).to eq(3)
      expect(result[:max_depth]).not_to eq(sampled_depths[1])
      expect(Ltr.config.logger).to have_received(:warn).with(/Iteration 1\/2: rejected.*max_depth.*#{sampled_depths[1]}.*ti\+/i)
    end

    it "finds a valid guided trial when all initial trials are rejected" do
      train_with_saturated_pair { |trial| trial == 1 }

      result = described_class.call(dataset, base_config, features: base_config.all_features)

      expect(sampled_depths.uniq.size).to eq(3)
      expect(result[:max_depth]).not_to eq(sampled_depths.first)
    end

    it "fails clearly after the search when no trial has finite bias" do
      train_with_saturated_pair { true }

      expect { described_class.call(dataset, base_config, features: base_config.all_features) }
        .to raise_error(/No valid.*trials/)
      expect(sampled_depths.uniq.size).to eq(3)
      expect(Ltr.config.logger).to have_received(:warn).with(/LHS init 1\/1: rejected.*max_depth.*ti\+/i)
    end
  end

  describe "input validation" do
    context "when the search space is unusable" do
      def config_with_optimization(overrides)
        OpenStruct.new(
          hyperparameters: base_config.hyperparameters,
          all_features: base_config.all_features,
          evaluation: base_config.evaluation,
          early_stopping_split: Ltr::Data::Splits::VAL,
          optimization_split: Ltr::Data::Splits::VAL,
          metric_to_optimize: base_config.metric_to_optimize,
          optimization: base_config.optimization.merge(overrides)
        )
      end

      it "raises when hyperparameter_search_space is not a hash" do
        config = config_with_optimization("hyperparameter_search_space" => [])

        expect { described_class.new(dataset, config, features: base_config.all_features).call }
          .to raise_error(Ltr::ConfigurationError, /hyperparameter_search_space must be a non-empty hash/)
      end

      it "raises when hyperparameter_search_space is empty" do
        config = config_with_optimization("hyperparameter_search_space" => {})

        expect { described_class.new(dataset, config, features: base_config.all_features).call }
          .to raise_error(Ltr::ConfigurationError, /hyperparameter_search_space must be a non-empty hash/)
      end
    end

    context "when config is nil" do
      it "raises ArgumentError during initialization" do
        expect { described_class.new(dataset, nil, features: []) }
          .to raise_error(ArgumentError, "config cannot be nil")
      end
    end

    context "when config is missing required keys" do
      it "raises ArgumentError for missing hyperparameters" do
        config = OpenStruct.new(
          all_features: base_config.all_features,
          optimization: base_config.optimization
        )

        expect { described_class.new(dataset, config, features: base_config.all_features) }
          .to raise_error(ArgumentError, "config missing required keys: hyperparameters")
      end

      it "raises ArgumentError for missing optimization" do
        config = OpenStruct.new(
          all_features: base_config.all_features,
          hyperparameters: base_config.hyperparameters
        )

        expect { described_class.new(dataset, config, features: base_config.all_features) }
          .to raise_error(ArgumentError, "config missing required keys: optimization")
      end

      it "raises ArgumentError for multiple missing keys" do
        config = OpenStruct.new

        expect { described_class.new(dataset, config, features: []) }
          .to raise_error(ArgumentError, "config missing required keys: hyperparameters, optimization")
      end
    end

    context "when optimization config is missing required keys" do
      it "raises KeyError for missing hyperparameter_search_space" do
        config = OpenStruct.new(
          hyperparameters: base_config.hyperparameters,
          all_features: base_config.all_features,
          optimization: {
            "metric_to_optimize" => "ndcg@10",
          }
        )

        expect { described_class.new(dataset, config, features: base_config.all_features) }
          .to raise_error(KeyError, /hyperparameter_search_space/)
      end

      it "raises ConfigurationError for missing metric_to_optimize" do
        config = OpenStruct.new(
          hyperparameters: base_config.hyperparameters,
          all_features: base_config.all_features,
          evaluation: base_config.evaluation,
          optimization: {
            "hyperparameter_search_space" => base_config.optimization["hyperparameter_search_space"],
          }
        )

        optimizer = described_class.new(dataset, config, features: base_config.all_features)

        expect { optimizer.call }
          .to raise_error(Ltr::ConfigurationError, /optimization\.metric_to_optimize must be one of .*\(got nil\)/)
      end
    end

    context "with a config loaded with validate: false" do
      def loader_with(optimization)
        config = {
          "model" => { "name" => "test_model", "type" => "xgboost", "hyperparameters" => { "objective" => "rank:ndcg" } },
          "search_time_features" => ["feature1", "feature2"],
          "training" => { "nthread" => 2, "modelling_dataset_path" => "modelling_dataset.csv", "s3_region" => "us-east-1" },
          "evaluation" => { "metrics" => ["ndcg@10"], "min_relevance_grade" => 1 },
          "optimization" => { "iterations" => 3, "n_init" => 2 }.merge(optimization),
        }
        file = Tempfile.new(["config", ".yml"])
        file.write(config.to_yaml)
        file.rewind
        Ltr::ConfigLoader.new(base_config_path: file.path, validate: false)
      end

      {
        "a misspelled metric" => [{ "metric_to_optimize" => "ndgc@12", "hyperparameter_search_space" => { "max_depth" => { "min" => 3, "max" => 10 } } }, /metric_to_optimize must be one of/],
        "a reversed integer range" => [{ "metric_to_optimize" => "ndcg@10", "hyperparameter_search_space" => { "max_depth" => { "min" => 10, "max" => 3 } } }, /max_depth min must be at most max/],
        "a reversed float range" => [{ "metric_to_optimize" => "ndcg@10", "hyperparameter_search_space" => { "learning_rate" => { "min" => 0.5, "max" => 0.1 } } }, /learning_rate min must be at most max/],
      }.each do |name, (optimization, message)|
        it "raises for #{name} before any model trains" do
          loader = loader_with(optimization)
          allow(Ltr::Train::XgbTrainer).to receive(:train_model)

          expect {
            described_class.new(Ltr::Optimize::OptimizationDataset.new(sample_dataframe, loader), loader, features: loader.all_features).call
          }.to raise_error(Ltr::ConfigurationError, message)
          expect(Ltr::Train::XgbTrainer).not_to have_received(:train_model)
        end
      end
    end
  end
end
