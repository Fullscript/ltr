# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Deploy::FeatureStoreDeployer do
  include_context "tmp_file_helper"

  let(:dataset_path) { "dataset.csv" }
  let(:feature_store) { { "features" => ["feature1", "feature2", "feature3"] } }
  let(:ssm_enabled) { false }
  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      modelling_dataset_path: dataset_path,
      feature_store: feature_store,
      ssm_enabled?: ssm_enabled,
      doc_id_field: "product_id"
    )
  end

  let(:csv_data) do
    [
      ["product_id", "feature1", "feature2", "feature3", "extra_column"],
      ["p1", "0.75", "45", "3", "ignored"],
      ["p2", "0.82", "23", "1", "ignored"],
      ["p1", "0.90", "50", "4", "ignored"],
      ["p3", "NaN", "12", "0", "ignored"],
      ["p4", "0.65", "", "2", "ignored"],
      ["", "0.55", "5", "1", "ignored"],
    ]
  end

  let(:dataset) { {} }
  let(:deployer) { described_class.new(config, dataset: dataset) }

  it "requires the parsed serving file" do
    expect { described_class.call(config) }.to raise_error(ArgumentError, /dataset/)
  end

  describe "#call" do
    context "with valid configuration and CSV data" do
      it "processes CSV data and generates feature store format" do
        write_file(dataset_path, csv_data.map { |row| CSV.generate_line(row) }.join)

        result = deployer.call

        expected_feature_store_data = {
          "feature1" => {
            "p1" => 0.75,
            "p2" => 0.82,
            "p4" => 0.65,
          },
          "feature2" => {
            "p1" => 45.0,
            "p2" => 23.0,
            "p3" => 12.0,
          },
          "feature3" => {
            "p1" => 3.0,
            "p2" => 1.0,
            "p3" => 0.0,
            "p4" => 2.0,
          },
        }

        expect(result).to eq(expected_feature_store_data)
      end

      it "does not log the empty feature store line" do
        write_file(dataset_path, csv_data.map { |row| CSV.generate_line(row) }.join)
        allow(Ltr.config.logger).to receive(:info)

        deployer.call

        expect(Ltr.config.logger).not_to have_received(:info).with(/No feature store features were selected/)
      end
    end

    context "with fallback feature totals in the serving file" do
      let(:csv_data) do
        [
          ["product_id", "feature1", "feature2", "feature3"],
          ["p1", "0.75", "45", "3"],
          ["p2", "", "", ""],
        ]
      end
      let(:fallback_feature_totals) do
        {
          "p1" => { "feature1" => 9.0, "feature2" => 9.0, "feature3" => 9.0 },
          "p2" => { "feature1" => 0.5, "feature2" => 7.0 },
        }
      end

      let(:dataset) { Ltr::Features::TransformStore.read_dataset(config) }

      before { write_file(dataset_path, csv_data.map { |row| CSV.generate_line(row) }.join) }

      it "fills a doc that has no CSV value from the fallback and keeps the CSV value of other docs" do
        Ltr::Features::TransformStore.write_dataset(config, [], [], fallback_feature_totals)

        expect(deployer.call).to eq(
          "feature1" => { "p1" => 0.75, "p2" => 0.5 },
          "feature2" => { "p1" => 45.0, "p2" => 7.0 },
          "feature3" => { "p1" => 3.0 }
        )
      end

      it "gives today's store when the serving file has no fallback key" do
        Ltr::Features::TransformStore.write_dataset(config, [], [])

        expect(deployer.call).to eq(
          "feature1" => { "p1" => 0.75 },
          "feature2" => { "p1" => 45.0 },
          "feature3" => { "p1" => 3.0 }
        )
      end
    end

    context "with missing feature store configuration" do
      let(:feature_store) { {} }

      it "raises error when features are missing" do
        expect { deployer.call }.to raise_error(/Missing feature_store config fields: features/)
      end
    end

    context "with empty features list" do
      let(:feature_store) { { "features" => [] } }

      it "returns no feature store without reading the dataset" do
        allow(Ltr::Deploy::FeatureExtractor).to receive(:call)

        expect(deployer.call).to be_nil
        expect(Ltr::Deploy::FeatureExtractor).not_to have_received(:call)
      end

      it "logs that the model is deployed without a feature store" do
        allow(Ltr.config.logger).to receive(:info)

        deployer.call

        expect(Ltr.config.logger).to have_received(:info).with("[FeatureStoreDeployer] No feature store features were selected, so the model is deployed without a feature store")
      end
    end

    [{}, ""].each do |invalid|
      context "with features set to #{invalid.inspect}" do
        let(:feature_store) { { "features" => invalid } }

        it "raises instead of returning no feature store" do
          expect { deployer.call }.to raise_error(/Missing feature_store config fields: features/)
        end
      end
    end

    context "with invalid dataset headers" do
      it "raises error when required columns are missing" do
        write_file(dataset_path, "product_id,feature1\n1,0.75\n")

        expect { deployer.call }.to raise_error(/Missing required columns in CSV: feature2, feature3/)
      end
    end
  end

  describe "optimized features from SSM" do
    let(:ssm_enabled) { true }

    it "builds the store from the features SSM returns instead of the configured ones" do
      write_file(dataset_path, "product_id,feature2\n1,45\n")
      allow(Ltr::Ssm::Loader).to receive(:call)
        .with(config, load_feature_store_features: true)
        .and_return({ feature_store_features: ["feature2"] })

      expect(deployer.call).to eq("feature2" => { "1" => 45.0 })
    end

    it "returns no feature store when SSM returns an empty feature_store_features list" do
      allow(Ltr::Ssm::Loader).to receive(:call).and_return({ feature_store_features: [] })

      expect(deployer.call).to be_nil
    end

    it "logs that the model is deployed without a feature store when SSM returns an empty list" do
      allow(Ltr::Ssm::Loader).to receive(:call).and_return({ feature_store_features: [] })
      allow(Ltr.config.logger).to receive(:info)

      deployer.call

      expect(Ltr.config.logger).to have_received(:info).with("[FeatureStoreDeployer] No feature store features were selected, so the model is deployed without a feature store")
    end

    it "raises when SSM returns no feature_store_features" do
      allow(Ltr::Ssm::Loader).to receive(:call).and_return({ feature_store_features: nil })

      expect { deployer.call }.to raise_error("No feature_store_features found in SSM data")
    end
  end

  describe "failure handling" do
    it "reports the error and raises it again" do
      allow(Ltr.config).to receive(:report_error)
      keyless_config = instance_double(Ltr::ConfigLoader, feature_store: {})

      expect { described_class.new(keyless_config, dataset: {}).call }.to raise_error("Missing feature_store config fields: features")

      expect(Ltr.config).to have_received(:report_error)
        .with(an_object_having_attributes(message: "Missing feature_store config fields: features"), message: "Error while deploying feature store data")
    end
  end

  describe ".for_deployment" do
    let(:store) { { "feature1" => { "1" => 0.5 } } }

    def config_with(feature_store)
      instance_double(Ltr::ConfigLoader, feature_store: feature_store)
    end

    before do
      allow(Ltr.config).to receive(:logger).and_return(instance_double(Logger, info: nil))
      allow(described_class).to receive(:call).and_return(store)
    end

    it "builds the store when include_in_deployment is true" do
      config = config_with("include_in_deployment" => true, "features" => ["feature1"])

      expect(described_class.for_deployment(config, dataset: dataset)).to eq(store)
      expect(described_class).to have_received(:call).with(config, dataset: dataset)
    end

    [false, nil, "true", 1].each do |value|
      it "returns nil when include_in_deployment is #{value.inspect}" do
        expect(described_class.for_deployment(config_with("include_in_deployment" => value), dataset: dataset)).to be_nil
        expect(described_class).not_to have_received(:call)
      end
    end

    it "does not log the empty feature store line when include_in_deployment is off" do
      described_class.for_deployment(config_with("include_in_deployment" => false), dataset: dataset)

      expect(Ltr.config.logger).not_to have_received(:info).with(/No feature store features were selected/)
    end

    it "returns nil when the config has no feature_store section" do
      expect(described_class.for_deployment(config_with(nil), dataset: dataset)).to be_nil
    end
  end
end
