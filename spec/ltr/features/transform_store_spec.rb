# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Features::TransformStore do
  include_context "tmp_file_helper"

  let(:steps) do
    [
      { "feature" => "view_count", "transform" => "log1p" },
      { "feature" => "view_count", "transform" => "z_score", "mean" => 1.5, "std" => 0.25 },
    ]
  end
  let(:config) { instance_double(Ltr::ConfigLoader, modelling_dataset_path: dataset_path) }

  describe "dataset file" do
    let(:names) { ["brand_acme", "brand_other"] }

    context "with a local dataset path" do
      let(:dataset_path) { "tmp/ltr/dataset.csv" }

      it "writes the steps and the names next to the dataset and reads them back" do
        described_class.write_dataset(config, steps, names)

        expect(File.exist?("tmp/ltr/dataset.serving.json")).to be(true)
        expect(described_class.read_dataset(config)).to eq("feature_transforms" => steps, "one_hot_columns" => names)
      end

      it "writes no fallback key when the fallback map is empty" do
        described_class.write_dataset(config, steps, names, {})

        expect(JSON.parse(File.read("tmp/ltr/dataset.serving.json"))).not_to have_key("fallback_feature_totals")
      end

      it "writes the fallback key when the fallback map has entries" do
        described_class.write_dataset(config, steps, names, "c" => { "view_count" => 8 })

        expect(JSON.parse(File.read("tmp/ltr/dataset.serving.json")).fetch("fallback_feature_totals")).to eq("c" => { "view_count" => 8 })
      end

      it "replaces an old file with empty lists" do
        described_class.write_dataset(config, steps, names)
        described_class.write_dataset(config, [], [])

        expect(described_class.read_dataset(config)).to eq("feature_transforms" => [], "one_hot_columns" => [])
      end

      it "raises, and names the aggregate task, when the file is missing" do
        expect { described_class.read_dataset(config) }
          .to raise_error(Ltr::ConfigurationError, /tmp\/ltr\/dataset\.serving\.json was not found.*ltr:aggregate again/)
      end

      it "raises the same error when only the two old files exist" do
        write_file("tmp/ltr/dataset.feature_transforms.json", JSON.generate(steps))
        write_file("tmp/ltr/dataset.one_hot_columns.json", JSON.generate(names))

        expect { described_class.read_dataset(config) }.to raise_error(Ltr::ConfigurationError, /ltr:aggregate again/)
      end

      it "deletes the file" do
        described_class.write_dataset(config, steps, names)

        described_class.delete_dataset(config)

        expect(File.exist?("tmp/ltr/dataset.serving.json")).to be(false)
      end

      it "does nothing when no file exists" do
        expect { described_class.delete_dataset(config) }.not_to raise_error
      end
    end

    context "with an S3 dataset path", :aws_s3 do
      let(:dataset_path) { "s3://some-bucket/data/dataset.csv" }
      let(:s3_client) { instance_double(Aws::S3::Client) }

      before { allow(Ltr.config).to receive(:s3_client).and_return(s3_client) }

      it "writes the steps and the names to one key next to the dataset key" do
        allow(s3_client).to receive(:put_object)

        described_class.write_dataset(config, steps, names)

        expect(s3_client).to have_received(:put_object).with(
          bucket: "some-bucket",
          key: "data/dataset.serving.json",
          body: JSON.generate("feature_transforms" => steps, "one_hot_columns" => names)
        )
      end

      it "reads them back" do
        body = JSON.generate("feature_transforms" => steps, "one_hot_columns" => names)
        allow(s3_client).to receive(:get_object)
          .with(bucket: "some-bucket", key: "data/dataset.serving.json")
          .and_return(instance_double(Aws::S3::Types::GetObjectOutput, body: StringIO.new(body)))

        expect(described_class.read_dataset(config)).to eq("feature_transforms" => steps, "one_hot_columns" => names)
      end

      it "deletes the object next to the dataset key" do
        allow(s3_client).to receive(:delete_object)

        described_class.delete_dataset(config)

        expect(s3_client).to have_received(:delete_object).with(bucket: "some-bucket", key: "data/dataset.serving.json")
      end

      it "raises the aggregate error when the object is missing" do
        allow(s3_client).to receive(:get_object).and_raise(Aws::S3::Errors::NoSuchKey.new(nil, "missing"))

        expect { described_class.read_dataset(config) }.to raise_error(Ltr::ConfigurationError, /ltr:aggregate again/)
      end

      it "lets AccessDenied through" do
        allow(s3_client).to receive(:get_object).and_raise(Aws::S3::Errors::AccessDenied.new(nil, "denied"))

        expect { described_class.read_dataset(config) }.to raise_error(Aws::S3::Errors::AccessDenied)
      end

      context "when aws-sdk-s3 is not loaded" do
        before do
          hide_const("Aws")
          allow(s3_client).to receive(:get_object).and_raise(IOError, "connection reset")
        end

        it "raises the client's own error, not a NameError" do
          expect { described_class.read_dataset(config) }.to raise_error(IOError, "connection reset")
        end
      end
    end
  end

  describe "model steps" do
    let(:dataset_path) { "unused.csv" }
    let(:booster) do
      XGBoost.train({ objective: "reg:squarederror" }, XGBoost::DMatrix.new([[1.0, 2.0], [3.0, 4.0]], label: [0, 1]), num_boost_round: 1)
    end

    it "round-trips the steps through a saved model file" do
      described_class.write_model_steps(booster, steps)
      FileUtils.mkdir_p("models")
      booster.save_model("models/model.ubj")

      loaded = XGBoost::Booster.new(model_file: "models/model.ubj")
      expect(described_class.read_model_steps(loaded)).to eq(steps)
    end

    it "replaces old steps with an empty list" do
      described_class.write_model_steps(booster, steps)
      described_class.write_model_steps(booster, [])

      expect(described_class.read_model_steps(booster)).to eq([])
    end

    it "reads no steps for a model saved without them" do
      expect(described_class.read_model_steps(booster)).to eq([])
    end
  end

  describe "model feature store" do
    let(:dataset_path) { "unused.csv" }
    let(:store) { { "brand_score" => { "7" => 0.25, "8" => 1.5 }, "popularity" => { "7" => 3.0 } } }
    let(:booster) do
      XGBoost.train({ objective: "reg:squarederror" }, XGBoost::DMatrix.new([[1.0, 2.0], [3.0, 4.0]], label: [0, 1]), num_boost_round: 1)
    end

    %w[ubj json].each do |extension|
      it "round-trips the store through a saved .#{extension} model file" do
        described_class.write_model_feature_store(booster, store)
        FileUtils.mkdir_p("models")
        booster.save_model("models/model.#{extension}")

        loaded = XGBoost::Booster.new(model_file: "models/model.#{extension}")
        expect(described_class.read_model_feature_store(loaded)).to eq(store)
      end
    end

    it "deletes the attribute when the store is nil" do
      described_class.write_model_feature_store(booster, store)
      described_class.write_model_feature_store(booster, nil)

      expect(booster.attr(described_class::FEATURE_STORE_ATTRIBUTE)).to be_nil
    end

    it "reads an empty store for a model saved without one" do
      expect(described_class.read_model_feature_store(booster)).to eq({})
    end
  end

  describe "model one-hot columns" do
    let(:dataset_path) { "unused.csv" }
    let(:names) { ["brand_acme", "brand_other"] }
    let(:booster) do
      XGBoost.train({ objective: "reg:squarederror" }, XGBoost::DMatrix.new([[1.0, 2.0], [3.0, 4.0]], label: [0, 1]), num_boost_round: 1)
    end

    it "round-trips the names, next to the steps, through a saved model file" do
      described_class.write_model_steps(booster, steps)
      described_class.write_model_one_hot_columns(booster, names)
      FileUtils.mkdir_p("models")
      booster.save_model("models/model.ubj")

      loaded = XGBoost::Booster.new(model_file: "models/model.ubj")
      expect(described_class.read_model_one_hot_columns(loaded)).to eq(names)
      expect(described_class.read_model_steps(loaded)).to eq(steps)
    end

    it "replaces old names with an empty list" do
      described_class.write_model_one_hot_columns(booster, names)
      described_class.write_model_one_hot_columns(booster, [])

      expect(described_class.read_model_one_hot_columns(booster)).to eq([])
    end

    it "reads no names for a model saved without them" do
      expect(described_class.read_model_one_hot_columns(booster)).to eq([])
    end

    it "stores the steps and the dataset's names together" do
      described_class.write_dataset(config, steps, names)

      described_class.write_model_attributes(booster, config)

      expect(described_class.read_model_steps(booster)).to eq(steps)
      expect(described_class.read_model_one_hot_columns(booster)).to eq(names)
    end
  end
end
