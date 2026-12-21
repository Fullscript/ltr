# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Train::XgbTrainer do
  let(:df) do
    Rover::DataFrame.new(
      qid: [1, 1, 1, 2, 2, 2, 3, 3, 3],
      feature1: [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9],
      feature2: [1.1, 1.2, 1.3, 1.4, 1.5, 1.6, 1.7, 1.8, 1.9],
      feature3: [2.1, 2.2, 2.3, 2.4, 2.5, 2.6, 2.7, 2.8, 2.9],
      label: [0, 1, 0, 0, 1, 0, 1, 0, 0],
      split: %w[train train train train train train test test test]
    )
  end

  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      modelling_dataset_path: "fake_path.csv",
      all_features: %i[feature1 feature2 feature3],
      early_stopping_split: Ltr::Data::Splits::VAL,
      hyperparameters: {
        "learning_rate" => 0.1,
        "n_estimators" => 10,
        "early_stopping_rounds" => 3,
      },
      ssm_enabled?: false,
      seed: 7,
      nthread: 4
    )
  end

  let(:dtrain) { instance_double(XGBoost::DMatrix, num_row: 6) }
  let(:deval) { instance_double(XGBoost::DMatrix, num_row: 3) }

  before do
    allow(Ltr::Data::DatasetLoader).to receive(:load).with(config).and_return(df)
    allow(Ltr::Data::Dataframe).to receive(:dmatrix_from_dataframe).and_return(dtrain, deval)
    allow(Ltr::Train::Utils).to receive(:filter_features).and_return(%i[feature1 feature2 feature3])
    allow(described_class).to receive(:train_model).and_return(instance_double(XGBoost::Booster, best_iteration: nil, save_config: "{}"))
  end

  describe ".train_model" do
    it "early-stops on the eval split alone" do
      allow(described_class).to receive(:train_model).and_call_original
      allow(XGBoost).to receive(:train)

      described_class.train_model(dtrain, deval, { n_estimators: 5 }, seed: 7)

      expect(XGBoost).to have_received(:train).with(
        { n_estimators: 5, seed: 7 },
        dtrain,
        hash_including(evals: [[deval, "eval"]])
      )
    end
  end

  describe ".train_model eval lines" do
    let(:log_io) { StringIO.new }
    let(:real_dtrain) { XGBoost::DMatrix.new([[0.1, 1.0], [0.2, 2.0], [0.3, 3.0], [0.4, 4.0]], label: [0, 1, 0, 1]) }
    let(:real_deval) { XGBoost::DMatrix.new([[0.5, 5.0], [0.6, 6.0]], label: [1, 0]) }
    let(:params) { { n_estimators: 5, objective: "reg:squarederror", eval_metric: "rmse" } }

    before do
      allow(described_class).to receive(:train_model).and_call_original
      allow(Ltr.config).to receive(:logger).and_return(Logger.new(log_io))
    end

    it "logs an eval line every N rounds and prints nothing to stdout" do
      expect {
        described_class.train_model(real_dtrain, real_deval, params.merge(verbose_eval: 2), seed: 1967)
      }.not_to output.to_stdout

      lines = log_io.string.lines.grep(/\[\d+\]\teval-rmse:/)
      expect(lines.map { |line| line[/\[(\d+)\]/, 1].to_i }).to eq([0, 2, 4])
      expect(lines.first).to match(/\[0\]\teval-rmse:\d+\.\d{5}\s*\z/)
    end

    it "logs every round when verbose_eval is true" do
      described_class.train_model(real_dtrain, real_deval, params.merge(verbose_eval: true), seed: 1967)

      expect(log_io.string.scan("\teval-rmse:").length).to eq(5)
    end

    it "logs no eval lines when verbose_eval is false" do
      expect {
        described_class.train_model(real_dtrain, real_deval, params.merge(verbose_eval: false), seed: 1967)
      }.not_to output.to_stdout

      expect(log_io.string).not_to include("eval-rmse")
    end
  end

  describe ".train_model" do
    let(:booster) { instance_double(XGBoost::Booster) }

    before do
      allow(described_class).to receive(:train_model).and_call_original
      allow(XGBoost).to receive(:train).and_return(booster)
    end

    it "passes nthread to XGBoost without adding it to the caller's hyperparameters" do
      hyperparameters = { objective: "rank:ndcg" }

      described_class.train_model(dtrain, deval, hyperparameters, seed: 7, nthread: 4)

      expect(XGBoost).to have_received(:train).with(
        hash_including(nthread: 4),
        dtrain,
        anything
      )
      expect(hyperparameters).to eq({ objective: "rank:ndcg" })
    end

    it "trains for the default number of rounds when n_estimators is missing" do
      described_class.train_model(dtrain, deval, { objective: "rank:ndcg" }, seed: 7)

      expect(XGBoost).to have_received(:train).with(
        anything,
        dtrain,
        hash_including(num_boost_round: 100)
      )
    end

    it "warns that it trains the default number of rounds when n_estimators is missing" do
      allow(Ltr.config.logger).to receive(:warn)

      described_class.train_model(dtrain, deval, { objective: "rank:ndcg" }, seed: 7)

      expect(Ltr.config.logger).to have_received(:warn).with(/n_estimators is missing.*100 rounds/)
    end

    it "does not warn when n_estimators is set" do
      allow(Ltr.config.logger).to receive(:warn)

      described_class.train_model(dtrain, deval, { n_estimators: 50 }, seed: 7)

      expect(Ltr.config.logger).not_to have_received(:warn)
    end

    it "passes n_estimators as the number of rounds" do
      described_class.train_model(dtrain, deval, { n_estimators: 50 }, seed: 7)

      expect(XGBoost).to have_received(:train).with(anything, dtrain, hash_including(num_boost_round: 50))
    end

    it "sets the seed and replaces a seed in the hyperparameters, leaving the caller's hash alone" do
      hyperparameters = { seed: 1, objective: "rank:ndcg" }

      described_class.train_model(dtrain, deval, hyperparameters, seed: 7)

      expect(XGBoost).to have_received(:train).with(hash_including(seed: 7), dtrain, anything)
      expect(hyperparameters).to eq(seed: 1, objective: "rank:ndcg")
    end

    it "requires a seed" do
      expect { described_class.train_model(dtrain, deval, { objective: "rank:ndcg" }) }
        .to raise_error(ArgumentError, /seed/)
    end

    it "omits nthread entirely when none is configured" do
      described_class.train_model(dtrain, deval, { objective: "rank:ndcg" }, seed: 7)

      expect(XGBoost).to have_received(:train).with(
        hash_excluding(:nthread),
        dtrain,
        anything
      )
    end

    it "maximizes early stopping for a ranking eval_metric" do
      described_class.train_model(dtrain, deval, { eval_metric: "ndcg@24", early_stopping_rounds: 10 }, seed: 7)

      expect(XGBoost).to have_received(:train).with(
        hash_including(eval_metric: "ndcg@24"),
        dtrain,
        hash_including(maximize: true, early_stopping_rounds: 10)
      )
    end

    it "minimizes early stopping for an error eval_metric" do
      described_class.train_model(dtrain, deval, { eval_metric: "rmse", early_stopping_rounds: 10 }, seed: 7)

      expect(XGBoost).to have_received(:train).with(
        anything,
        dtrain,
        hash_including(maximize: false)
      )
    end

    it "maximizes early stopping for a ranking objective without an eval_metric" do
      described_class.train_model(dtrain, deval, { objective: "rank:ndcg", early_stopping_rounds: 10 }, seed: 7)

      expect(XGBoost).to have_received(:train).with(
        anything,
        dtrain,
        hash_including(maximize: true)
      )
    end

    it "minimizes early stopping when neither eval_metric nor objective is maximized" do
      described_class.train_model(dtrain, deval, { objective: "reg:squarederror", early_stopping_rounds: 10 }, seed: 7)

      expect(XGBoost).to have_received(:train).with(
        anything,
        dtrain,
        hash_including(maximize: false)
      )
    end
  end

  describe ".predict" do
    let(:rows) { Array.new(100) { |i| [i / 100.0, (i * 37 % 100) / 100.0] } }
    let(:dmatrix) do
      XGBoost::DMatrix.new(rows, label: rows.map { |row| (row[0] * 3).round }).tap { |matrix| matrix.group = [100] }
    end

    [1, 2].each do |num_parallel_tree|
      it "uses only the rounds up to the best round after early stopping ran past it (num_parallel_tree: #{num_parallel_tree})" do
        booster = XGBoost.train(
          { objective: "rank:ndcg", eval_metric: "ndcg@10", max_depth: 6, learning_rate: 0.5, num_parallel_tree: num_parallel_tree },
          dmatrix,
          num_boost_round: 200,
          evals: [[dmatrix, "eval"]],
          early_stopping_rounds: 3,
          maximize: true,
          verbose_eval: false
        )
        expect(booster.num_boosted_rounds).to be > booster.best_iteration + 1

        best_round_trees = (booster.best_iteration + 1) * num_parallel_tree
        expect(described_class.predict(booster, dmatrix)).to eq(booster.predict(dmatrix, ntree_limit: best_round_trees))
        expect(described_class.predict(booster, dmatrix)).not_to eq(booster.predict(dmatrix))
      end
    end

    it "uses every tree when the model has no best round" do
      booster = XGBoost.train({ objective: "rank:ndcg" }, dmatrix, num_boost_round: 5, verbose_eval: false)

      expect(booster.best_iteration).to be_nil
      expect(described_class.predict(booster, dmatrix)).to eq(booster.predict(dmatrix))
    end
  end

  describe ".maximized_eval_metric?" do
    it "recognizes the metrics XGBoost scores higher-is-better" do
      %w[ndcg ndcg@24 map map@10 auc aucpr pre@5 recall@10].each do |metric|
        expect(described_class.maximized_eval_metric?(metric)).to be(true), "expected #{metric} to be maximized"
      end
    end

    it "ignores the minus suffix that keeps empty queries at 0" do
      expect(described_class.maximized_eval_metric?("ndcg-")).to be(true)
      expect(described_class.maximized_eval_metric?("map-")).to be(true)
      expect(described_class.maximized_eval_metric?("map@5-")).to be(true)
    end

    it "returns false for a metric with no name before the cutoff, so XGBoost raises its own error" do
      expect(described_class.maximized_eval_metric?("@")).to be(false)
    end

    it "does not recognize error metrics" do
      ["rmse", "mae", "logloss", "error@0.5"].each do |metric|
        expect(described_class.maximized_eval_metric?(metric)).to be(false), "expected #{metric.inspect} to be minimized"
      end
    end

    it "falls back to the objective when the eval_metric is missing" do
      expect(described_class.maximized_eval_metric?(nil, "rank:ndcg")).to be(true)
      expect(described_class.maximized_eval_metric?("", "rank:pairwise")).to be(true)
    end

    it "prefers the eval_metric over the objective" do
      expect(described_class.maximized_eval_metric?("rmse", "rank:ndcg")).to be(false)
    end

    it "does not recognize a missing metric with a non-ranking objective" do
      expect(described_class.maximized_eval_metric?(nil)).to be(false)
      expect(described_class.maximized_eval_metric?(nil, "reg:squarederror")).to be(false)
      expect(described_class.maximized_eval_metric?(nil, "binary:logistic")).to be(false)
    end
  end

  describe "#call" do
    it "processes data and calls train_model with correct parameters" do
      described_class.call(config)

      expect(Ltr::Data::DatasetLoader).to have_received(:load).with(config)
      expect(Ltr::Train::Utils).to have_received(:filter_features).with(
        df,
        %i[feature1 feature2 feature3],
        "training"
      )
      expect(Ltr::Data::Dataframe).to have_received(:dmatrix_from_dataframe).with(
        df,
        %i[feature1 feature2 feature3],
        split: "train"
      )
      expect(Ltr::Data::Dataframe).to have_received(:dmatrix_from_dataframe).with(
        df,
        %i[feature1 feature2 feature3],
        split: "test"
      )
      expect(described_class).to have_received(:train_model).with(
        dtrain,
        deval,
        hash_including(learning_rate: 0.1, n_estimators: 10, early_stopping_rounds: 3),
        seed: 7,
        nthread: 4
      )
    end

    context "with a real booster" do
      let(:rows) { Array.new(100) { |i| [i / 100.0, (i * 37 % 100) / 100.0] } }
      let(:real_dmatrix) do
        XGBoost::DMatrix.new(rows, label: rows.map { |row| (row[0] * 3).round }).tap { |matrix| matrix.group = [100] }
      end
      let(:hyperparameters) do
        {
          "objective" => "rank:ndcg",
          "eval_metric" => "ndcg@10",
          "max_depth" => 6,
          "learning_rate" => 0.5,
          "n_estimators" => 200,
          "early_stopping_rounds" => 3,
        }
      end

      before do
        allow(config).to receive(:hyperparameters).and_return(hyperparameters)
        allow(described_class).to receive(:train_model).and_call_original
        allow(Ltr::Data::Dataframe).to receive(:dmatrix_from_dataframe).and_return(real_dmatrix)
      end

      it "returns a model that holds only the rounds up to the best round" do
        first_run = described_class.train_model(real_dmatrix, real_dmatrix, hyperparameters.transform_keys(&:to_sym), seed: 7, nthread: 4)
        expect(first_run.num_boosted_rounds).to be > first_run.best_iteration + 1

        booster = described_class.call(config)

        expect(booster.num_boosted_rounds).to eq(first_run.best_iteration + 1)
        expect(booster.best_iteration).to be_nil
        expect(booster.predict(real_dmatrix)).to eq(first_run.predict(real_dmatrix, ntree_limit: first_run.best_iteration + 1))
      end

      it "trains with `config.seed` in the first run and the retrain, not the seed in the hyperparameters" do
        hyperparameters["seed"] = 99
        allow(XGBoost).to receive(:train).and_call_original

        booster = described_class.call(config)

        expect(booster.num_boosted_rounds).to be < hyperparameters["n_estimators"]
        expect(XGBoost).to have_received(:train).twice
        expect(XGBoost).to have_received(:train).with(hash_including(seed: 7), any_args).twice
      end

      it "trains once when the best round is the last round" do
        hyperparameters["n_estimators"] = 2
        hyperparameters["early_stopping_rounds"] = 50

        booster = described_class.call(config)

        expect(described_class).to have_received(:train_model).once
        expect(booster.best_iteration + 1).to eq(booster.num_boosted_rounds)
      end

      it "rejects the final booster when it has non-finite position bias" do
        hyperparameters.merge!("lambdarank_unbiased" => true, "n_estimators" => 1)
        hyperparameters.delete("early_stopping_rounds")
        dmatrix = XGBoost::DMatrix.new([[1.0], [0.0]], label: [1, 0])
        dmatrix.group = [2]
        dmatrix.send(:set_float_info, "base_margin", [20.0, 0.0])
        allow(Ltr::Data::Dataframe).to receive(:dmatrix_from_dataframe).and_return(dmatrix)

        expect { described_class.call(config) }.to raise_error(/XGBoost.*non-finite.*ti\+/)
      end

      it "trains once and returns the model as it is when early stopping is off" do
        hyperparameters.delete("early_stopping_rounds")
        hyperparameters["n_estimators"] = 5

        booster = described_class.call(config)

        expect(described_class).to have_received(:train_model).once
        expect(booster.num_boosted_rounds).to eq(5)
        expect(booster.best_iteration).to be_nil
      end

      it "omits null hyperparameters when training from config" do
        hyperparameters["max_depth"] = nil
        hyperparameters["n_estimators"] = 2
        hyperparameters.delete("early_stopping_rounds")

        booster = described_class.call(config)

        expect(booster.num_boosted_rounds).to eq(2)
        expect(described_class).to have_received(:train_model).with(
          real_dmatrix, real_dmatrix,
          { objective: "rank:ndcg", eval_metric: "ndcg@10", learning_rate: 0.5, n_estimators: 2 },
          seed: 7, nthread: 4
        )
      end
    end

    context "when the dataset has a val split" do
      let(:df) do
        Rover::DataFrame.new(
          qid: [1, 1, 1, 2, 2, 2, 3, 3, 3],
          feature1: [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9],
          feature2: [1.1, 1.2, 1.3, 1.4, 1.5, 1.6, 1.7, 1.8, 1.9],
          feature3: [2.1, 2.2, 2.3, 2.4, 2.5, 2.6, 2.7, 2.8, 2.9],
          label: [0, 1, 0, 0, 1, 0, 1, 0, 0],
          split: %w[train train train val val val test test test]
        )
      end

      it "early stops on val and never touches test" do
        described_class.call(config)

        expect(Ltr::Data::Dataframe).to have_received(:dmatrix_from_dataframe).with(
          df,
          %i[feature1 feature2 feature3],
          split: "val"
        )
        expect(Ltr::Data::Dataframe).not_to have_received(:dmatrix_from_dataframe).with(
          df,
          anything,
          split: "test"
        )
      end
    end

    context "when some features are missing" do
      it "uses filtered features for training" do
        df_missing_feature3 = Rover::DataFrame.new(
          qid: [1, 1, 1, 2, 2, 2, 3, 3, 3],
          feature1: [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9],
          feature2: [1.1, 1.2, 1.3, 1.4, 1.5, 1.6, 1.7, 1.8, 1.9],
          label: [0, 1, 0, 0, 1, 0, 1, 0, 0],
          split: %w[train train train train train train test test test]
        )

        allow(Ltr.config.logger).to receive(:info)
        allow(Ltr.config.logger).to receive(:warn)
        allow(Ltr::Data::DatasetLoader).to receive(:load).with(config).and_return(df_missing_feature3)
        allow(Ltr::Data::Csv).to receive_messages(read: df_missing_feature3, standardize_nans: df_missing_feature3)
        allow(Ltr::Train::Utils).to receive(:filter_features).and_call_original

        described_class.call(config)

        expect(Ltr::Train::Utils).to have_received(:filter_features).with(
          df_missing_feature3,
          %i[feature1 feature2 feature3],
          "training"
        )
        expect(Ltr.config.logger).to have_received(:warn).with(
          "Missing features in dataset: feature3. These features will be excluded for training."
        )
        expect(Ltr::Data::Dataframe).to have_received(:dmatrix_from_dataframe).with(
          df_missing_feature3,
          %i[feature1 feature2],
          split: "train"
        )
        expect(Ltr::Data::Dataframe).to have_received(:dmatrix_from_dataframe).with(
          df_missing_feature3,
          %i[feature1 feature2],
          split: "test"
        )
      end
    end
  end

  describe "SSM integration" do
    let(:ssm_config) do
      instance_double(
        Ltr::ConfigLoader,
        modelling_dataset_path: "fake_path.csv",
        all_features: %i[feature1 feature2 feature3],
        early_stopping_split: Ltr::Data::Splits::VAL,
        hyperparameters: {
          "learning_rate" => 0.1,
          "n_estimators" => 10,
          "early_stopping_rounds" => 3,
        },
        ssm_enabled?: true,
        optimization: {
          "hyperparameter_search_space" => {
            "learning_rate" => { "min" => 0.1, "max" => 0.3 },
            "n_estimators" => { "min" => 10, "max" => 30 },
            "max_depth" => { "min" => 3, "max" => 8 },
          },
        },
        seed: 7,
        nthread: 4
      )
    end

    let(:ssm_loader_result) do
      {
        all_features: %i[feature1 feature2 feature4],
        hyperparameters: {
          "learning_rate" => 0.2,
          "n_estimators" => 20,
          "max_depth" => 6,
        },
      }
    end

    before do
      allow(Ltr::Data::DatasetLoader).to receive(:load).and_return(df)
      allow(Ltr::Ssm::Loader).to receive(:call).and_return(ssm_loader_result)
    end

    context "when SSM is enabled and working" do
      it "loads features and hyperparameters from SSM" do
        described_class.call(ssm_config)

        expect(Ltr::Ssm::Loader).to have_received(:call).with(
          ssm_config,
          load_all_features: true,
          load_hyperparameters: true
        )
        expect(Ltr::Train::Utils).to have_received(:filter_features).with(
          df,
          %i[feature1 feature2 feature4],
          "training"
        )
        expect(described_class).to have_received(:train_model).with(
          dtrain,
          deval,
          hash_including(learning_rate: 0.2, n_estimators: 20, max_depth: 6),
          seed: 7,
          nthread: 4
        )
      end

      it "applies SSM values only for searched keys before training" do
        ssm_config.optimization.fetch("hyperparameter_search_space").delete("n_estimators")
        ssm_config.hyperparameters["lambdarank_num_pair_per_sample"] = 8
        ssm_loader_result[:hyperparameters]["gamma"] = 1

        described_class.call(ssm_config)

        expect(described_class).to have_received(:train_model).with(
          dtrain,
          deval,
          { early_stopping_rounds: 3, lambdarank_num_pair_per_sample: 8, learning_rate: 0.2, max_depth: 6, n_estimators: 10 },
          seed: 7,
          nthread: 4
        )
      end

      it "normalizes config and SSM keys before applying searched overrides" do
        ssm_config.hyperparameters[:learning_rate] = 0.15
        ssm_loader_result[:hyperparameters][:max_depth] = ssm_loader_result[:hyperparameters].delete("max_depth")

        described_class.call(ssm_config)

        expect(described_class).to have_received(:train_model).with(
          dtrain,
          deval,
          hash_including(learning_rate: 0.2, max_depth: 6),
          seed: 7,
          nthread: 4
        )
      end

      it "uses config hyperparameters and SSM features when the search space is absent" do
        allow(ssm_config).to receive(:optimization).and_return({})

        described_class.call(ssm_config)

        expect(Ltr::Train::Utils).to have_received(:filter_features).with(df, %i[feature1 feature2 feature4], "training")
        expect(described_class).to have_received(:train_model).with(
          dtrain,
          deval,
          { early_stopping_rounds: 3, learning_rate: 0.1, n_estimators: 10 },
          seed: 7,
          nthread: 4
        )
      end

      it "warns about ignored SSM keys and logs the applied count" do
        ssm_config.optimization.fetch("hyperparameter_search_space").delete("n_estimators")
        ssm_loader_result[:hyperparameters]["gamma"] = 1
        ssm_config.hyperparameters["verbose_eval"] = false
        ssm_loader_result[:hyperparameters]["verbose_eval"] = false
        allow(Ltr.config.logger).to receive(:warn)
        allow(Ltr.config.logger).to receive(:info)

        described_class.call(ssm_config)

        expect(Ltr.config.logger).to have_received(:warn).with("Ignored SSM hyperparameters outside the search space: n_estimators: ssm=20 config=10, gamma: ssm=1 config=(not set)")
        expect(Ltr.config.logger).to have_received(:info).with("Applied 2 SSM hyperparameters")
      end

      it "logs zero applied SSM keys when the search space is absent" do
        allow(ssm_config).to receive(:optimization).and_return({})
        allow(Ltr.config.logger).to receive(:warn)
        allow(Ltr.config.logger).to receive(:info)

        described_class.call(ssm_config)

        expect(Ltr.config.logger).to have_received(:warn).with("Ignored SSM hyperparameters outside the search space: learning_rate: ssm=0.2 config=0.1, n_estimators: ssm=20 config=10, max_depth: ssm=6 config=(not set)")
        expect(Ltr.config.logger).to have_received(:info).with("Applied 0 SSM hyperparameters")
      end

      it "logs all applied SSM keys without an ignored-key warning" do
        allow(Ltr.config.logger).to receive(:warn)
        allow(Ltr.config.logger).to receive(:info)

        described_class.call(ssm_config)

        expect(Ltr.config.logger).not_to have_received(:warn).with(/Ignored SSM hyperparameters/)
        expect(Ltr.config.logger).to have_received(:info).with("Applied 3 SSM hyperparameters")
      end

      it "does not warn when ignored SSM values match config" do
        ssm_config.optimization.fetch("hyperparameter_search_space").delete("n_estimators")
        ssm_loader_result[:hyperparameters]["n_estimators"] = 10
        ssm_config.hyperparameters["gamma"] = nil
        ssm_loader_result[:hyperparameters]["gamma"] = nil
        ssm_config.hyperparameters["verbose_eval"] = false
        ssm_loader_result[:hyperparameters]["verbose_eval"] = false
        allow(Ltr.config.logger).to receive(:warn)
        allow(Ltr.config.logger).to receive(:info)

        described_class.call(ssm_config)

        expect(Ltr.config.logger).not_to have_received(:warn).with(/Ignored SSM hyperparameters/)
        expect(Ltr.config.logger).to have_received(:info).with("Applied 2 SSM hyperparameters")
      end

      it "omits null config values and passes symbol keys after merging SSM values" do
        ssm_config.hyperparameters[:max_depth] = nil
        ssm_loader_result[:hyperparameters].delete("max_depth")

        described_class.call(ssm_config)

        expect(described_class).to have_received(:train_model).with(
          dtrain, deval,
          { early_stopping_rounds: 3, learning_rate: 0.2, n_estimators: 20 },
          seed: 7, nthread: 4
        )
      end
    end

    context "when SSM is enabled but features are missing" do
      let(:ssm_loader_result_missing_features) do
        {
          all_features: nil,
          hyperparameters: { "learning_rate" => 0.2 },
        }
      end

      it "raises ArgumentError for missing features" do
        allow(Ltr::Ssm::Loader).to receive(:call).and_return(ssm_loader_result_missing_features)

        expect {
          described_class.call(ssm_config)
        }.to raise_error(ArgumentError, "SSM is enabled but all_features not found in SSM")
      end
    end

    context "when SSM is enabled but hyperparameters are missing" do
      let(:ssm_loader_result_missing_hyperparameters) do
        {
          all_features: %i[feature1 feature2],
          hyperparameters: nil,
        }
      end

      it "raises ArgumentError for missing hyperparameters" do
        allow(Ltr::Ssm::Loader).to receive(:call).and_return(ssm_loader_result_missing_hyperparameters)

        expect {
          described_class.call(ssm_config)
        }.to raise_error(ArgumentError, "SSM is enabled but hyperparameters not found in SSM")
      end
    end

    context "when SSM is enabled but loader fails" do
      it "raises the original error", :aws_ssm do
        allow(Ltr::Ssm::Loader).to receive(:call).and_raise(Aws::SSM::Errors::ParameterNotFound.new(nil, "Parameter not found"))

        expect {
          described_class.call(ssm_config)
        }.to raise_error(Aws::SSM::Errors::ParameterNotFound)
      end
    end

    context "when SSM is disabled" do
      it "uses config values instead of SSM" do
        described_class.call(config)

        expect(Ltr::Ssm::Loader).not_to have_received(:call)
        expect(Ltr::Train::Utils).to have_received(:filter_features).with(
          df,
          %i[feature1 feature2 feature3],
          "training"
        )
        expect(described_class).to have_received(:train_model).with(
          dtrain,
          deval,
          hash_including(learning_rate: 0.1, n_estimators: 10, early_stopping_rounds: 3),
          seed: 7,
          nthread: 4
        )
      end
    end
  end
end
