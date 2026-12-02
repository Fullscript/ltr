# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Deploy::LocalDeployer do
  include_context "tmp_file_helper"

  let(:model_path) { File.expand_path("models/model.ubj") }
  let(:attributes) { {} }
  let(:booster) { instance_double(XGBoost::Booster) }
  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      local_deploy_enabled?: local_enabled,
      local_deploy_path: local_path,
      modelling_dataset_path: "dataset.csv",
      feature_store: feature_store_config,
      deploy: {},
      ssm_enabled?: false,
      doc_id_field: "product_id"
    )
  end
  let(:feature_store_config) { nil }

  before do
    allow(booster).to receive(:save_model) { |path| File.write(path, "model") }
    allow(booster).to receive(:set_attr) { |**attrs| attributes.merge!(attrs) }
    allow(booster).to receive(:attr) { |key| attributes[key] }
    allow(Ltr.config).to receive(:logger).and_return(instance_double(Logger, info: nil, warn: nil))
    Ltr::Features::TransformStore.write_dataset(config, [], [])
  end

  context "when local deploy is enabled with a path" do
    let(:local_enabled) { true }
    let(:local_path) { model_path }

    it "saves the booster to a temp file in the same folder, then renames it over the path" do
      saved_to = nil
      allow(booster).to receive(:save_model) do |path|
        saved_to = path
        File.write(path, "model")
      end

      described_class.call(config: config, booster: booster)

      expect(saved_to).not_to eq(model_path)
      expect(File.dirname(saved_to)).to eq(File.dirname(model_path))
      expect(File.extname(saved_to)).to eq(File.extname(model_path))
      expect(File.read(model_path)).to eq("model")
      expect(File.exist?(saved_to)).to be(false)
    end

    it "keeps the old model when saving fails" do
      FileUtils.mkdir_p(File.dirname(model_path))
      File.write(model_path, "old")
      allow(booster).to receive(:save_model) do |path|
        File.write(path, "half")
        raise "disk full"
      end

      expect { described_class.call(config: config, booster: booster) }.to raise_error("disk full")

      expect(File.read(model_path)).to eq("old")
      expect(Dir.children(File.dirname(model_path))).to eq(["model.ubj"])
    end

    it "replaces a symlink at the path with a regular file and leaves the link target unchanged" do
      target = File.expand_path("shared/model.ubj")
      FileUtils.mkdir_p(File.dirname(target))
      File.write(target, "old")
      FileUtils.mkdir_p(File.dirname(model_path))
      File.symlink(target, model_path)

      described_class.call(config: config, booster: booster)

      expect(File.symlink?(model_path)).to be(false)
      expect(File.read(model_path)).to eq("model")
      expect(File.read(target)).to eq("old")
    end

    it "uses a new temp file for each save" do
      saved_to = []
      allow(booster).to receive(:save_model) do |path|
        saved_to << path
        File.write(path, "model")
      end

      2.times { described_class.call(config: config, booster: booster) }

      expect(saved_to.uniq.size).to eq(2)
    end

    it "raises, without saving, when the dataset has no serving file" do
      Ltr::Features::TransformStore.delete_dataset(config)

      expect { described_class.call(config: config, booster: booster) }
        .to raise_error(Ltr::ConfigurationError, /ltr:aggregate/)
      expect(booster).not_to have_received(:save_model)
    end

    it "replaces names already in the booster with an empty list when the dataset lists no names" do
      attributes[:one_hot_columns] = '["stale"]'

      described_class.call(config: config, booster: booster)

      expect(attributes[:one_hot_columns]).to eq("[]")
    end

    it "gives a model reloaded from the saved file both the steps and the one-hot column names" do
      steps = [{ "feature" => "brand_acme", "transform" => "z_score", "mean" => 0.5, "std" => 0.5 }]
      Ltr::Features::TransformStore.write_dataset(config, steps, ["brand_acme"])
      real_booster = XGBoost.train({ objective: "reg:squarederror" }, XGBoost::DMatrix.new([[0.0], [1.0]], label: [0, 1]), num_boost_round: 1)

      described_class.call(config: config, booster: real_booster)

      reloaded = XGBoost::Booster.new(model_file: model_path)
      expect(Ltr::Features::TransformStore.read_model_steps(reloaded)).to eq(steps)
      expect(Ltr::Features::TransformStore.read_model_one_hot_columns(reloaded)).to eq(["brand_acme"])
    end

    context "when the feature store is included in the deployment" do
      let(:feature_store_config) { { "include_in_deployment" => true, "features" => ["view_count"] } }
      let(:store) { { "view_count" => { "1" => 0.0, "2" => 4.0 } } }

      before do
        dataset = Rover::DataFrame.new([
          { qid: 0, product_id: "1", view_count: 0, split: "train" },
          { qid: 1, product_id: "2", view_count: 4, split: "train" },
        ])
        Ltr::DatasetAggregation::DatasetSaver.call(config, dataset)
      end

      it "reads the serving file once for the model attributes and the fallback totals" do
        serving_path = "dataset.serving.json"
        allow(File).to receive(:read).and_call_original

        described_class.call(config: config, booster: booster)

        expect(File).to have_received(:read).with(serving_path).once
      end

      it "stores the feature store in the model before it saves it, with no sagemaker_bucket and no feature_store.path" do
        stored_at_save = nil
        allow(booster).to receive(:save_model) do |path|
          stored_at_save = Ltr::Features::TransformStore.read_model_feature_store(booster)
          File.write(path, "model")
        end

        described_class.call(config: config, booster: booster)

        expect(stored_at_save).to eq(store)
      end

      it "clears the feature store from the booster after the save, so a SageMaker deploy of the same booster does not carry it" do
        described_class.call(config: config, booster: booster)

        expect(attributes[:feature_store]).to be_nil
      end

      it "clears the feature store from the booster when the save raises" do
        allow(booster).to receive(:save_model).and_raise("disk full")

        expect { described_class.call(config: config, booster: booster) }.to raise_error("disk full")

        expect(attributes[:feature_store]).to be_nil
      end
    end

    context "when the feature store is included but has no features" do
      let(:feature_store_config) { { "include_in_deployment" => true, "features" => [] } }

      before do
        dataset = Rover::DataFrame.new([{ qid: 0, product_id: "1", view_count: 0, split: "train" }])
        Ltr::DatasetAggregation::DatasetSaver.call(config, dataset)
      end

      it "saves the model with no feature store" do
        stored_at_save = :unset
        allow(booster).to receive(:save_model) do |path|
          stored_at_save = booster.attr(:feature_store)
          File.write(path, "model")
        end

        described_class.call(config: config, booster: booster)

        expect(stored_at_save).to be_nil
        expect(File).to exist(model_path)
      end
    end

    context "when include_in_deployment is false" do
      let(:feature_store_config) { { "include_in_deployment" => false, "features" => ["view_count"] } }

      it "stores no feature store in the model" do
        stored_at_save = :unset
        allow(booster).to receive(:save_model) do |path|
          stored_at_save = booster.attr(:feature_store)
          File.write(path, "model")
        end

        described_class.call(config: config, booster: booster)

        expect(stored_at_save).to be_nil
      end
    end

    %w[feature_transforms one_hot_columns].each do |missing_key|
      it "refuses to save a model when the serving file omits #{missing_key}" do
        serving_data = { "feature_transforms" => [], "one_hot_columns" => [] }
        serving_data.delete(missing_key)
        File.write("dataset.serving.json", JSON.generate(serving_data))
        real_booster = XGBoost.train({ objective: "reg:squarederror" }, XGBoost::DMatrix.new([[0.0], [1.0]], label: [0, 1]), num_boost_round: 1)

        expect { described_class.call(config: config, booster: real_booster) }.to raise_error(KeyError, /#{missing_key}/)
        expect(File).not_to exist(model_path)
        expect(real_booster.attr(:feature_transforms)).to be_nil
        expect(real_booster.attr(:one_hot_columns)).to be_nil
      end
    end

    it "returns the saved path" do
      result = described_class.call(config: config, booster: booster)

      expect(result).to eq({ path: model_path })
    end
  end

  context "when local deploy is disabled" do
    let(:local_enabled) { false }
    let(:local_path) { model_path }

    it "raises ConfigurationError" do
      expect {
        described_class.call(config: config, booster: booster)
      }.to raise_error(Ltr::ConfigurationError, /deploy\.local must be true/)
    end
  end

  context "when local deploy is enabled without a path" do
    let(:local_enabled) { true }
    let(:local_path) { nil }

    it "raises ConfigurationError" do
      expect {
        described_class.call(config: config, booster: booster)
      }.to raise_error(Ltr::ConfigurationError, /deploy\.local_path is required/)
    end
  end
end
