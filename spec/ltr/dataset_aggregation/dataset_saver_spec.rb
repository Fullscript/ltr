# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::DatasetSaver do
  let(:sample_dataset) do
    Rover::DataFrame.new([
      {
        user_query: "vitamin d",
        product_id: "123",
        click_count: 5,
        purchase_count: 2,
        bm25_score: 2.1,
        split: "train",
      },
      {
        user_query: "vitamin d",
        product_id: "456",
        click_count: 3,
        purchase_count: 1,
        bm25_score: 1.8,
        split: "train",
      },
      {
        user_query: "magnesium",
        product_id: "789",
        click_count: 2,
        purchase_count: 1,
        bm25_score: 1.5,
        split: "test",
      },
    ])
  end

  let(:dataset_path) { "tmp/ltr/dataset.csv" }

  let(:config) do
    config_double = instance_double(Ltr::ConfigLoader)
    allow(config_double).to receive(:modelling_dataset_path).and_return(dataset_path)
    config_double
  end

  describe "relative modelling_dataset_path with a root that is not the working directory" do
    let(:dataset) { Rover::DataFrame.new([{ "doc_id" => "a", "f1" => 1.0 }]) }

    it "writes and reads the same file under Ltr.config.root" do
      Dir.mktmpdir do |root|
        Dir.mktmpdir do |elsewhere|
          Ltr.config.root = root
          base = File.join(elsewhere, "base.yml")
          File.write(base, {
            "model" => { "name" => "m", "type" => "xgboost" },
            "training" => { "modelling_dataset_path" => "data/ltr.csv" },
          }.to_yaml)
          config = Ltr::ConfigLoader.new(base_config_path: base, validate: false)

          Dir.chdir(elsewhere) do
            described_class.call(config, dataset)
            expect(File.exist?(File.join(root, "data/ltr.csv.gz"))).to be(true)
            expect(File.exist?(File.join(elsewhere, "data/ltr.csv.gz"))).to be(false)
            expect(Ltr::Data::Csv.read(config).length).to eq(1)
          end
        end
      end
    end
  end

  it "rejects a modelling_dataset_path override" do
    expect { described_class.new(config, sample_dataset, modelling_dataset_path: "other.csv") }.to raise_error(ArgumentError)
  end

  describe "call" do
    context "with valid input" do
      context "when saving locally" do
        let(:dataset_path) { "tmp/dataset.csv" }
        let(:service) { described_class.new(config, sample_dataset) }

        before do
          allow(FileUtils).to receive(:mkdir_p)
          allow(sample_dataset).to receive(:to_csv).and_return("csv_content")
          allow(File).to receive(:binwrite)
        end

        it "creates directory for local path" do
          service.call

          expect(FileUtils).to have_received(:mkdir_p)
        end

        it "saves compressed file with .gz extension" do
          service.call

          expect(sample_dataset).to have_received(:to_csv)
          expect(File).to have_received(:binwrite) do |path, data|
            expect(path).to eq("tmp/dataset.csv.gz")

            decompressed = Zlib.gunzip(data)
            expect(decompressed).to eq("csv_content")
          end
        end
      end

      context "when saving to S3", :aws_s3 do
        let(:dataset_path) { "s3://test-bucket/ltr/datasets/dataset.csv" }
        let(:service) { described_class.new(config, sample_dataset) }
        let(:s3_client_double) { instance_double(Aws::S3::Client) }

        before do
          allow(Ltr.config).to receive(:s3_client).and_return(s3_client_double)
          allow(s3_client_double).to receive(:put_object)
          allow(sample_dataset).to receive(:to_csv).and_return("csv_content")
        end

        it "uploads compressed data to S3 using the configured client" do
          service.call

          expect(Ltr.config).to have_received(:s3_client)
          expect(s3_client_double).to have_received(:put_object) do |args|
            expect(args[:bucket]).to eq("test-bucket")
            expect(args[:key]).to eq("ltr/datasets/dataset.csv.gz")

            decompressed = Zlib.gunzip(args[:body])
            expect(decompressed).to eq("csv_content")
          end
        end
      end
    end

    context "with invalid input" do
      let(:dataset_path) { "test.csv" }

      it "raises error when dataset is nil" do
        service = described_class.new(config, nil)

        expect { service.call }.to raise_error(ArgumentError, /Dataset is required/)
      end

      it "raises error when dataset is not a DataFrame" do
        service = described_class.new(config, "not a dataframe")

        expect { service.call }.to raise_error(ArgumentError, /Dataset must be a Rover::DataFrame/)
      end

      it "raises error when modelling_dataset_path doesn't end with .csv" do
        allow(config).to receive(:modelling_dataset_path).and_return("/tmp/invalid/file.parquet")
        service = described_class.new(config, sample_dataset)

        expect { service.call }.to raise_error(ArgumentError, /Modelling dataset path must end with .csv/)
      end
    end
  end
end
