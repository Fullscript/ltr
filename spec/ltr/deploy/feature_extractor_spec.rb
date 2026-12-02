# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Deploy::FeatureExtractor do
  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      modelling_dataset_path: "/path/to/dataset.csv",
      doc_id_field: "product_id"
    )
  end

  let(:features) { ["feature1", "feature2", "feature3"] }

  let(:csv_data) do
    [
      ["product_id", "feature1", "feature2", "feature3", "extra_column"],
      ["1", "0.75", "45", "3", "ignored"],
      ["2", "0.82", "23", "1", "ignored"],
      ["1", "0.90", "50", "4", "ignored"],
      ["3", "NaN", "12", "0", "ignored"],
      ["4", "0.65", "", "2", "ignored"],
      ["", "0.55", "5", "1", "ignored"],
      [nil, "0.45", "8", "2", "ignored"],
      ["5", nil, "10", "1", "ignored"],
    ]
  end

  let(:sample_df) do
    headers = csv_data[0]
    rows = csv_data[1..]
    column_data = {}
    headers.each_with_index do |header, col_index|
      column_data[header] = rows.map { |row| row[col_index] }
    end

    Rover::DataFrame.new(column_data)
  end

  let(:extractor) { described_class.new(config, features) }

  before do
    allow(Ltr::Data::Csv).to receive(:read).with(config).and_return(sample_df)
  end

  describe "#call" do
    context "with valid configuration and CSV data" do
      it "extracts document features correctly" do
        result = extractor.call

        expect(result).to eq({
          "1" => {
            "feature1" => 0.75,
            "feature2" => 45.0,
            "feature3" => 3.0,
          },
          "2" => {
            "feature1" => 0.82,
            "feature2" => 23.0,
            "feature3" => 1.0,
          },
          "3" => {
            "feature2" => 12.0,
            "feature3" => 0.0,
          },
          "4" => {
            "feature1" => 0.65,
            "feature3" => 2.0,
          },
          "5" => {
            "feature2" => 10.0,
            "feature3" => 1.0,
          },
        })
      end

      it "properly parses numeric values as floats" do
        result = extractor.call

        expect(result["1"]["feature2"]).to be_a(Float)
        expect(result["1"]["feature2"]).to eq(45.0)

        expect(result["1"]["feature1"]).to be_a(Float)
        expect(result["1"]["feature1"]).to eq(0.75)

        expect(result["1"]["feature3"]).to be_a(Float)
        expect(result["1"]["feature3"]).to eq(3.0)
      end

      it "excludes documents with no valid features" do
        csv_with_invalid_product = [
          ["product_id", "feature1", "feature2", "feature3"],
          ["1", "0.75", "45", "3"],
          ["6", "NaN", "", nil],
        ]

        invalid_df = Rover::DataFrame.new({
          "product_id" => csv_with_invalid_product[1..].pluck(0),
          "feature1" => csv_with_invalid_product[1..].pluck(1),
          "feature2" => csv_with_invalid_product[1..].pluck(2),
          "feature3" => csv_with_invalid_product[1..].pluck(3),
        })

        allow(Ltr::Data::Csv).to receive(:read).with(config).and_return(invalid_df)

        result = extractor.call

        expect(result.keys).not_to include("6")
        expect(result.keys).to contain_exactly("1")
      end
    end

    context "with values as the CSV reader types them" do
      let(:sample_df) do
        Rover::DataFrame.new(
          "product_id" => [101, 102],
          "feature1" => [1.0e-05, -2.5],
          "feature2" => ["  red ", "7"],
          "feature3" => [3, 4]
        )
      end

      it "stringifies numeric doc ids and converts numeric values to floats, including exponents and negatives" do
        result = extractor.call

        expect(result["101"]).to include("feature1" => 1.0e-05, "feature3" => 3.0)
        expect(result["102"]).to include("feature1" => -2.5, "feature2" => 7.0)
      end

      it "passes a non-numeric value through, trimmed" do
        expect(extractor.call["101"]["feature2"]).to eq("red")
      end
    end

    context "with a one-hot flag column" do
      let(:sample_df) do
        Rover::DataFrame.new("product_id" => ["a", "b"], "brand_acme" => [0, 1])
      end

      it "stores a flag of 0 as 0.0 and a flag of 1 as 1.0" do
        result = described_class.new(config, ["brand_acme"]).call

        expect(result).to eq("a" => { "brand_acme" => 0.0 }, "b" => { "brand_acme" => 1.0 })
      end
    end

    context "with empty features list" do
      let(:empty_features) { [] }
      let(:extractor_with_empty_features) { described_class.new(config, empty_features) }

      it "raises ArgumentError when features list is empty" do
        expect {
          extractor_with_empty_features.call
        }.to raise_error(ArgumentError, "Features cannot be empty")
      end
    end

    context "with missing dataset path in config" do
      let(:config_without_dataset) do
        instance_double(
          Ltr::ConfigLoader,
          modelling_dataset_path: nil,
          doc_id_field: "product_id"
        )
      end

      let(:extractor_without_dataset) { described_class.new(config_without_dataset, features) }

      it "raises ArgumentError when dataset path is missing" do
        expect {
          extractor_without_dataset.call
        }.to raise_error(ArgumentError, "Missing modelling_dataset_path in config")
      end
    end

    context "with a custom doc_id_field" do
      let(:config) do
        instance_double(
          Ltr::ConfigLoader,
          modelling_dataset_path: "/path/to/dataset.csv",
          doc_id_field: "item_id"
        )
      end

      let(:sample_df) do
        Rover::DataFrame.new("item_id" => ["a", "b"], "feature1" => ["0.5", "0.6"], "feature2" => ["1", "2"], "feature3" => ["3", "4"])
      end

      it "keys the result by the configured doc id column" do
        expect(extractor.call.keys).to eq(["a", "b"])
      end
    end

    context "with a real config that sets no doc_id_field" do
      include_context "tmp_file_helper"

      let(:config) do
        write_file("config.yml", "dataset_builder:\n  query_id_field: query_id\ntraining:\n  modelling_dataset_path: /path/to/dataset.csv\n")
        Ltr::ConfigLoader.new(base_config_path: "config.yml", validate: false)
      end

      let(:sample_df) do
        Rover::DataFrame.new("doc_id" => ["a", "b"], "feature1" => ["0.5", "0.6"], "feature2" => ["1", "2"], "feature3" => ["3", "4"])
      end

      it "keys the result by the default doc_id column" do
        expect(extractor.call.keys).to eq(["a", "b"])
      end
    end

    context "with a dataset written by DatasetSaver" do
      let(:dataset_dir) { Dir.mktmpdir }
      let(:local_path) { File.join(dataset_dir, "ltr_dataset.csv") }
      let(:local_config) do
        instance_double(
          Ltr::ConfigLoader,
          modelling_dataset_path: local_path,
          doc_id_field: "product_id"
        )
      end

      let(:saved_df) do
        Rover::DataFrame.new(
          "product_id" => [1, 2],
          "feature1" => [0.75, 0.82],
          "feature2" => [45, 23],
          "feature3" => [3, 1]
        )
      end

      before do
        allow(Ltr::Data::Csv).to receive(:read).and_call_original
        Ltr::DatasetAggregation::DatasetSaver.call(local_config, saved_df)
      end

      after { FileUtils.remove_entry(dataset_dir) }

      it "reads the .csv.gz file the saver wrote" do
        expect(File.exist?("#{local_path}.gz")).to be(true)
        expect(File.exist?(local_path)).to be(false)

        result = described_class.new(local_config, features).call

        expect(result).to eq({
          "1" => { "feature1" => 0.75, "feature2" => 45.0, "feature3" => 3.0 },
          "2" => { "feature1" => 0.82, "feature2" => 23.0, "feature3" => 1.0 },
        })
      end
    end

    context "with a dataset whose doc ids are all digits" do
      include_context "tmp_file_helper"

      let(:local_config) do
        instance_double(Ltr::ConfigLoader, modelling_dataset_path: "ltr_dataset.csv", doc_id_field: "product_id")
      end

      before do
        allow(Ltr::Data::Csv).to receive(:read).and_call_original
        write_file("ltr_dataset.csv", "qid,product_id,feature1\n1,10234,0.2\n2,00123,0.3\n")
      end

      it "keys the feature store by the ids as written" do
        result = described_class.new(local_config, ["feature1"]).call

        expect(result.keys).to eq(["10234", "00123"])
      end
    end

    context "with missing local dataset file" do
      before do
        allow(File).to receive(:exist?).with("/path/to/dataset.csv").and_return(false)
        allow(File).to receive(:exist?).with("/path/to/dataset.csv.gz").and_return(false)
        allow(Ltr::Data::Csv).to receive(:read).and_call_original
      end

      it "raises error when local dataset file does not exist" do
        expect {
          extractor.call
        }.to raise_error("Dataset file not found: /path/to/dataset.csv")
      end
    end

    context "with S3 dataset path" do
      let(:s3_config) do
        instance_double(
          Ltr::ConfigLoader,
          modelling_dataset_path: "s3://test-bucket/dataset.csv",
          doc_id_field: "product_id"
        )
      end

      let(:s3_extractor) { described_class.new(s3_config, features) }

      before do
        allow(Ltr::Data::Csv).to receive(:read).with(s3_config).and_return(sample_df)
      end

      it "reads S3 dataset paths" do
        result = s3_extractor.call

        expect(result).to be_a(Hash)
        expect(result.keys).to include("1", "2")
      end
    end

    context "with invalid dataset headers" do
      let(:df_with_missing_headers) do
        Rover::DataFrame.new({
          "product_id" => ["1"],
          "feature1" => ["0.75"],
        })
      end

      before do
        allow(Ltr::Data::Csv).to receive(:read).with(config).and_return(df_with_missing_headers)
      end

      it "raises error when required columns are missing" do
        expect {
          extractor.call
        }.to raise_error("Missing required columns in CSV: feature2, feature3")
      end
    end

    context "with missing doc_id column" do
      let(:df_without_doc_id) do
        Rover::DataFrame.new({
          "feature1" => ["0.75"],
          "feature2" => ["45"],
          "feature3" => ["3"],
        })
      end

      before do
        allow(Ltr::Data::Csv).to receive(:read).with(config).and_return(df_without_doc_id)
      end

      it "raises error when doc_id column is missing" do
        expect {
          extractor.call
        }.to raise_error("Missing required columns in CSV: product_id")
      end
    end
  end
end
