# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Train::XgbEvaluator do
  let(:df) do
    Rover::DataFrame.new(
      qid: [1, 1, 1, 2, 2, 2, 3, 3, 3, 4, 4, 4],
      feature1: [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1.0, 1.1, 1.2],
      feature2: [1.1, 1.2, 1.3, 1.4, 1.5, 1.6, 1.7, 1.8, 1.9, 2.0, 2.1, 2.2],
      feature3: [2.1, 2.2, 2.3, 2.4, 2.5, 2.6, 2.7, 2.8, 2.9, 3.0, 3.1, 3.2],
      label: [0, 1, 0, 0, 1, 0, 1, 0, 0, 0, 2, 0],
      split: %w[train train train train train train test test test test test test]
    )
  end

  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      modelling_dataset_path: "fake_path.csv",
      all_features: %i[feature1 feature2 feature3],
      evaluation: { "metrics" => ["ndcg@5", "mrr", "precision@1"], "min_relevance_grade" => 1 },
      evaluation_split: Ltr::Data::Splits::TEST,
      ssm_enabled?: false
    )
  end

  let(:model) { instance_double(XGBoost::Booster, best_iteration: nil) }
  let(:dtest) { instance_double(XGBoost::DMatrix) }

  before do
    allow(Ltr::Data::Csv).to receive_messages(read: df, standardize_nans: df)
    allow(Ltr::Train::Utils).to receive(:filter_features).and_return(%i[feature1 feature2 feature3])
    allow(XGBoost::DMatrix).to receive(:new).and_return(dtest)
    allow(model).to receive_messages(predict: [0.9, 0.2, 0.5, 0.0, 3.0, 5.0], feature_names: nil, save_config: "{}")
  end

  describe "#call" do
    it "evaluates the model and returns aggregated metrics" do
      result = described_class.call(config, model)

      expect(Ltr::Data::Csv).to have_received(:read).with(config)
      expect(Ltr::Data::Csv).to have_received(:standardize_nans).with(df)
      expect(Ltr::Train::Utils).to have_received(:filter_features).with(
        df,
        %i[feature1 feature2 feature3],
        "evaluation"
      )
      expect(XGBoost::DMatrix).to have_received(:new)
      expect(model).to have_received(:predict).with(dtest)

      expect(result).to eq({ "ndcg@5" => 0.8155, "mrr" => 0.75, "precision@1" => 0.5 })
    end

    context "when some features are missing" do
      it "uses filtered features for evaluation" do
        df_missing_feature3 = Rover::DataFrame.new(
          qid: [1, 1, 1, 2, 2, 2, 3, 3, 3, 4, 4, 4],
          feature1: [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1.0, 1.1, 1.2],
          feature2: [1.1, 1.2, 1.3, 1.4, 1.5, 1.6, 1.7, 1.8, 1.9, 2.0, 2.1, 2.2],
          label: [0, 1, 0, 0, 1, 0, 1, 0, 0, 0, 2, 0],
          split: %w[train train train train train train test test test test test test]
        )

        allow(Ltr.config.logger).to receive(:info)
        allow(Ltr.config.logger).to receive(:warn)
        allow(Ltr::Data::Csv).to receive_messages(read: df_missing_feature3, standardize_nans: df_missing_feature3)
        allow(Ltr::Train::Utils).to receive(:filter_features).and_call_original

        result = described_class.call(config, model)

        expect(Ltr::Train::Utils).to have_received(:filter_features).with(
          df_missing_feature3,
          %i[feature1 feature2 feature3],
          "evaluation"
        )
        expect(Ltr.config.logger).to have_received(:warn).with(
          "Missing features in dataset: feature3. These features will be excluded for evaluation."
        )
        expect(result).to eq({ "ndcg@5" => 0.8155, "mrr" => 0.75, "precision@1" => 0.5 })
      end
    end

    context "with graded labels" do
      let(:graded_df) do
        df.dup.tap { |frame| frame[:label] = [0, 1, 0, 0, 1, 0, 1, 2, 4, 2, 4, 1] }
      end

      let(:exp_gain_missing_config) do
        instance_double(
          Ltr::ConfigLoader,
          modelling_dataset_path: "fake_path.csv",
          all_features: %i[feature1 feature2 feature3],
          evaluation: { "metrics" => ["ndcg@5", "mrr", "precision@1"], "min_relevance_grade" => 1 },
          evaluation_split: Ltr::Data::Splits::TEST,
          ssm_enabled?: false
        )
      end

      before do
        allow(Ltr::Data::Csv).to receive_messages(read: graded_df, standardize_nans: graded_df)
      end

      def lambdarank_save_config(ndcg_exp_gain)
        { learner: { objective: { lambdarank_param: { ndcg_exp_gain: ndcg_exp_gain } } } }.to_json
      end

      let(:linear_gain_config) do
        instance_double(
          Ltr::ConfigLoader,
          modelling_dataset_path: "fake_path.csv",
          all_features: %i[feature1 feature2 feature3],
          evaluation: { "metrics" => ["ndcg@5", "mrr", "precision@1"], "min_relevance_grade" => 1 },
          hyperparameters: { "ndcg_exp_gain" => false },
          evaluation_split: Ltr::Data::Splits::TEST,
          ssm_enabled?: false
        )
      end

      it "reports exponential-gain NDCG when the booster saved no gain, as XGBoost trains" do
        result = described_class.call(exp_gain_missing_config, model)

        expect(result).to eq({ "ndcg@5" => 0.6879, "mrr" => 1.0, "precision@1" => 1.0 })
      end

      it "reports linear-gain NDCG when the booster trained with ndcg_exp_gain false and the config leaves out the key" do
        allow(model).to receive(:save_config).and_return(lambdarank_save_config("0"))

        result = described_class.call(exp_gain_missing_config, model)

        expect(result).to eq({ "ndcg@5" => 0.7851, "mrr" => 1.0, "precision@1" => 1.0 })
      end

      it "reports exponential-gain NDCG when the booster trained with ndcg_exp_gain true and the config says false" do
        allow(model).to receive(:save_config).and_return(lambdarank_save_config("1"))

        result = described_class.call(linear_gain_config, model)

        expect(result).to eq({ "ndcg@5" => 0.6879, "mrr" => 1.0, "precision@1" => 1.0 })
      end
    end

    context "with a smoothed conversion rate target" do
      let(:rate_df) do
        df.dup.tap do |frame|
          frame[:label] = [0.06, 0.06, 0.06, 0.06, 0.06, 0.06, 0.06, 0.06, 0.35, 0.06, 0.06, 0.28]
        end
      end

      let(:grade_config) do
        instance_double(
          Ltr::ConfigLoader,
          modelling_dataset_path: "fake_path.csv",
          all_features: %i[feature1 feature2 feature3],
          evaluation: { "metrics" => ["mrr", "precision@1"], "min_relevance_grade" => 1 },
          evaluation_split: Ltr::Data::Splits::TEST,
          ssm_enabled?: false
        )
      end

      let(:percentile_config) do
        instance_double(
          Ltr::ConfigLoader,
          modelling_dataset_path: "fake_path.csv",
          all_features: %i[feature1 feature2 feature3],
          evaluation: { "metrics" => ["mrr", "precision@1"], "min_relevance_percentile" => 60 },
          evaluation_split: Ltr::Data::Splits::TEST,
          ssm_enabled?: false
        )
      end

      let(:both_keys_config) do
        instance_double(
          Ltr::ConfigLoader,
          modelling_dataset_path: "fake_path.csv",
          all_features: %i[feature1 feature2 feature3],
          evaluation: {
            "metrics" => ["mrr", "precision@1"],
            "min_relevance_grade" => 1,
            "min_relevance_percentile" => 60,
          },
          evaluation_split: Ltr::Data::Splits::TEST,
          ssm_enabled?: false
        )
      end

      before do
        allow(Ltr::Data::Csv).to receive_messages(read: rate_df, standardize_nans: rate_df)
      end

      it "reports zero for every threshold metric under min_relevance_grade" do
        result = described_class.call(grade_config, model)

        expect(result).to eq({ "mrr" => 0.0, "precision@1" => 0.0 })
      end

      it "reports informative threshold metrics under min_relevance_percentile" do
        result = described_class.call(percentile_config, model)

        expect(result).to eq({ "mrr" => 0.75, "precision@1" => 0.5 })
      end

      it "prefers min_relevance_grade when both keys are set" do
        result = described_class.call(both_keys_config, model)

        expect(result).to eq({ "mrr" => 0.0, "precision@1" => 0.0 })
      end
    end

    it "raises when the evaluation config has no metrics" do
      allow(config).to receive(:evaluation).and_return({ "min_relevance_grade" => 1 })

      expect { described_class.call(config, model) }
        .to raise_error(ArgumentError, "Missing 'metrics' in config.evaluation")
    end

    it "raises when the evaluation config has neither min_relevance_grade nor min_relevance_percentile" do
      allow(config).to receive(:evaluation).and_return({ "metrics" => ["mrr"] })

      expect { described_class.call(config, model) }
        .to raise_error(ArgumentError, "Missing 'min_relevance_grade' or 'min_relevance_percentile' in config.evaluation")
    end

    it "raises InvalidDatasetError if two required columns are missing" do
      bad_df = df.except(:qid, :split)
      allow(Ltr::Data::Csv).to receive_messages(read: bad_df, standardize_nans: bad_df)

      expect {
        described_class.call(config, model)
      }.to raise_error(Ltr::InvalidDatasetError, "Missing required columns: qid, split. Required: qid, label, split")
    end
  end

  describe "SSM integration" do
    let(:ssm_config) do
      instance_double(
        Ltr::ConfigLoader,
        modelling_dataset_path: "fake_path.csv",
        all_features: %i[feature1 feature2 feature3],
        evaluation: { "metrics" => ["ndcg@5", "mrr", "precision@1"], "min_relevance_grade" => 1 },
        evaluation_split: Ltr::Data::Splits::TEST,
        ssm_enabled?: true
      )
    end

    let(:ssm_loader_result) do
      {
        all_features: %i[feature1 feature2 feature4],
      }
    end

    before do
      allow(Ltr::Ssm::Loader).to receive(:call).and_return(ssm_loader_result)
    end

    context "when SSM is enabled and working" do
      it "loads features from SSM and filters them" do
        result = described_class.call(ssm_config, model)

        expect(Ltr::Ssm::Loader).to have_received(:call).with(
          ssm_config,
          load_all_features: true
        )
        expect(Ltr::Train::Utils).to have_received(:filter_features).with(
          df,
          %i[feature1 feature2 feature4],
          "evaluation"
        )
        expect(result).to eq({ "ndcg@5" => 0.8155, "mrr" => 0.75, "precision@1" => 0.5 })
      end
    end

    context "when SSM is enabled but features are missing" do
      let(:ssm_loader_result_missing_features) do
        {
          all_features: nil,
        }
      end

      it "raises ArgumentError for missing features" do
        allow(Ltr::Ssm::Loader).to receive(:call).and_return(ssm_loader_result_missing_features)

        expect {
          described_class.call(ssm_config, model)
        }.to raise_error(ArgumentError, "SSM is enabled but all_features not found in SSM")
      end
    end

    context "when SSM is enabled but loader fails" do
      it "raises the original error", :aws_ssm do
        allow(Ltr::Ssm::Loader).to receive(:call).and_raise(Aws::SSM::Errors::ParameterNotFound.new(nil, "Parameter not found"))

        expect {
          described_class.call(ssm_config, model)
        }.to raise_error(Aws::SSM::Errors::ParameterNotFound)
      end
    end

    context "when SSM is disabled" do
      it "uses config values instead of SSM" do
        result = described_class.call(config, model)

        expect(Ltr::Ssm::Loader).not_to have_received(:call)
        expect(Ltr::Train::Utils).to have_received(:filter_features).with(
          df,
          %i[feature1 feature2 feature3],
          "evaluation"
        )
        expect(result).to eq({ "ndcg@5" => 0.8155, "mrr" => 0.75, "precision@1" => 0.5 })
      end
    end
  end

  describe "#evaluate_model" do
    let(:evaluator) { described_class.new(config, model, df: df) }

    it "reuses a shared evaluation cache across evaluations" do
      evaluation_cache = Ltr::Train::EvaluationCache.new(df, split: Ltr::Data::Splits::TEST, config: config)
      cache_creation_calls = 0
      allow(Ltr::Train::EvaluationCache).to receive(:new).and_wrap_original do |original_method, *args, **kwargs|
        cache_creation_calls += 1
        original_method.call(*args, **kwargs)
      end

      evaluator.evaluate_model(model, df, %i[feature1 feature2 feature3], evaluation_cache: evaluation_cache)
      evaluator.evaluate_model(model, df, %i[feature1 feature2], evaluation_cache: evaluation_cache)

      expect(cache_creation_calls).to eq(0)
      expect(model).to have_received(:predict).twice
    end

    it "rebuilds the prediction DMatrix only when the feature set changes" do
      evaluation_cache = Ltr::Train::EvaluationCache.new(df, split: Ltr::Data::Splits::TEST, config: config)
      allow(XGBoost::DMatrix).to receive(:new).and_call_original

      evaluator.evaluate_model(model, df, %i[feature1 feature2], evaluation_cache: evaluation_cache)
      evaluator.evaluate_model(model, df, %i[feature1 feature2], evaluation_cache: evaluation_cache)
      evaluator.evaluate_model(model, df, %i[feature1], evaluation_cache: evaluation_cache)

      expect(XGBoost::DMatrix).to have_received(:new).twice
    end
  end
end
