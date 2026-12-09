# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::DatasetPipeline do
  let(:dataset_builder_config) { {} }

  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      seed: 123,
      debug_mode?: false,
      dataset_enricher: nil,
      label_transformer: nil,
      hit_ids_field: "query_response_hit_ids",
      query_id_field: "query_id",
      doc_id_field: "doc_id",
      dataset_builder: dataset_builder_config,
      modelling_dataset_path: "tmp/ltr/dataset.csv"
    )
  end

  let(:mock_ubi_data) do
    {
      queries: [
        { "query_id" => "q1", "user_query" => "test query", "timestamp" => Time.zone.now, "query_attributes" => { "bm25_scores" => { "prodA" => { "bm25_name" => 0.90 } } } },
      ],
      events: [
        { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
      ],
    }
  end
  let(:mock_dataset) { instance_double(Rover::DataFrame, length: 1, keys: ["qid", "label"]) }
  let(:feature_transform_steps) { [{ "feature" => "view_count", "transform" => "log1p" }] }
  let(:one_hot_columns) { ["brand_acme"] }
  let(:builder) do
    instance_double(
      Ltr::DatasetAggregation::DatasetBuilder,
      call: mock_dataset, feature_transform_steps: feature_transform_steps, one_hot_columns: one_hot_columns, fallback_feature_totals: {}
    )
  end
  let(:mock_enriched_dataset) { Rover::DataFrame.new({ "qid" => [1], "label" => [1], "popularity" => [2.5] }) }

  let(:host_enricher_class) do
    Class.new(Ltr::DatasetAggregation::DatasetEnricher) do
      def self.call(dataset, config:)
      end
    end
  end

  before do
    stub_const("MyApp::Ltr::DatasetEnricher", host_enricher_class)
    allow(Ltr::DatasetAggregation::UbiDataLoader).to receive(:call)
    allow(Ltr::DatasetAggregation::DatasetBuilder).to receive(:new).and_return(builder)
    allow(Ltr::DatasetAggregation::DatasetSaver).to receive(:call)
    allow(Ltr::Features::TransformStore).to receive(:write_dataset)
    allow(Ltr::Features::TransformStore).to receive(:delete_dataset)
    allow(MyApp::Ltr::DatasetEnricher).to receive(:call)
  end

  describe ".call" do
    context "when all services succeed without enricher" do
      before do
        allow(Ltr::DatasetAggregation::UbiDataLoader).to receive(:call).and_return(mock_ubi_data)
        allow(Ltr::DatasetAggregation::DatasetSaver).to receive(:call).and_return(true)
      end

      it "calls all three services in the correct order without enricher" do
        result = described_class.call(config)

        expect(result).to be_a(Ltr::PipelineResult)
        expect(result[:rows]).to eq(1)
        expect(result[:enriched]).to be(false)

        expect(Ltr::DatasetAggregation::UbiDataLoader).to have_received(:call).ordered
        expect(Ltr::DatasetAggregation::DatasetBuilder).to have_received(:new).with(config, mock_ubi_data).ordered
        expect(Ltr::DatasetAggregation::DatasetSaver).to have_received(:call).with(config, mock_dataset).ordered
        expect(MyApp::Ltr::DatasetEnricher).not_to have_received(:call)
      end

      it "saves the feature transform steps and the one-hot column names the builder left" do
        described_class.call(config)

        expect(Ltr::Features::TransformStore).to have_received(:write_dataset).with(config, feature_transform_steps, one_hot_columns, {})
      end
    end

    context "when all services succeed with enricher enabled" do
      let(:config_with_enricher) do
        instance_double(
          Ltr::ConfigLoader,
          seed: 123,
          debug_mode?: false,
          dataset_enricher: "MyApp::Ltr::DatasetEnricher",
          label_transformer: nil,
          hit_ids_field: "query_response_hit_ids",
          doc_id_field: "doc_id",
          dataset_builder: dataset_builder_config,
          modelling_dataset_path: "tmp/ltr/dataset.csv"
        )
      end

      before do
        allow(Ltr::DatasetAggregation::UbiDataLoader).to receive(:call).and_return(mock_ubi_data)
        allow(MyApp::Ltr::DatasetEnricher).to receive(:call).and_return(mock_enriched_dataset)
        allow(Ltr::DatasetAggregation::DatasetSaver).to receive(:call).and_return(true)
      end

      it "calls all services including enricher in the correct order" do
        described_class.call(config_with_enricher)

        expect(Ltr::DatasetAggregation::UbiDataLoader).to have_received(:call).ordered
        expect(Ltr::DatasetAggregation::DatasetBuilder).to have_received(:new).with(config_with_enricher, mock_ubi_data).ordered
        expect(MyApp::Ltr::DatasetEnricher).to have_received(:call).with(mock_dataset, config: config_with_enricher).ordered
        expect(Ltr::DatasetAggregation::DatasetSaver).to have_received(:call).with(config_with_enricher, mock_enriched_dataset).ordered
      end

      it "saves the one-hot column names of the builder unchanged when the enricher added no text column" do
        described_class.call(config_with_enricher)

        expect(Ltr::Features::TransformStore).to have_received(:write_dataset).with(config_with_enricher, feature_transform_steps, one_hot_columns, {})
        expect(Ltr::DatasetAggregation::DatasetSaver).to have_received(:call).with(config_with_enricher, mock_enriched_dataset)
      end

      context "when the enricher adds a text column" do
        let(:mock_enriched_dataset) do
          Rover::DataFrame.new({ "qid" => [1, 2], "label" => [1, 0], "doc_id" => ["d1", "d2"], "brand" => ["acme", "zeta"] })
        end
        let(:mock_dataset) { instance_double(Rover::DataFrame, length: 2, keys: ["qid", "label", "doc_id"]) }
        let(:one_hot_columns) { ["query_type_brand"] }

        it "saves the dataset with one flag per value in place of the text column" do
          described_class.call(config_with_enricher)

          expect(Ltr::DatasetAggregation::DatasetSaver).to have_received(:call) do |_config, saved|
            expect(saved.keys).to eq(["qid", "label", "doc_id", "brand_acme", "brand_zeta"])
            expect(saved["brand_acme"].to_a).to eq([1, 0])
          end
        end

        it "adds the flag names after the one-hot column names of the builder" do
          described_class.call(config_with_enricher)

          expect(Ltr::Features::TransformStore).to have_received(:write_dataset)
            .with(config_with_enricher, feature_transform_steps, ["query_type_brand", "brand_acme", "brand_zeta"], {})
        end

        it "counts the flags in the result columns" do
          expect(described_class.call(config_with_enricher)[:columns]).to eq(5)
        end
      end
    end

    context "when UbiDataLoader fails" do
      let(:error_message) { "Failed to connect to OpenSearch" }

      before do
        allow(Ltr::DatasetAggregation::UbiDataLoader).to receive(:call).and_raise(StandardError.new(error_message))
      end

      it "raises the error without calling subsequent services" do
        expect do
          described_class.call(config)
        end.to raise_error(StandardError, error_message)

        expect(Ltr::DatasetAggregation::UbiDataLoader).to have_received(:call)
        expect(Ltr::DatasetAggregation::DatasetBuilder).not_to have_received(:new)
        expect(Ltr::DatasetAggregation::DatasetSaver).not_to have_received(:call)
      end
    end

    context "when DatasetBuilder fails" do
      let(:error_message) { "Invalid UBI data format" }

      before do
        allow(Ltr::DatasetAggregation::UbiDataLoader).to receive(:call).and_return(mock_ubi_data)
        allow(builder).to receive(:call).and_raise(ArgumentError.new(error_message))
      end

      it "raises the error without calling DatasetSaver" do
        expect do
          described_class.call(config)
        end.to raise_error(ArgumentError, error_message)

        expect(Ltr::DatasetAggregation::UbiDataLoader).to have_received(:call)
        expect(Ltr::DatasetAggregation::DatasetBuilder).to have_received(:new).with(config, mock_ubi_data)
        expect(Ltr::DatasetAggregation::DatasetSaver).not_to have_received(:call)
      end
    end

    context "when dataset enricher class is invalid" do
      let(:config_with_bad_enricher) do
        instance_double(
          Ltr::ConfigLoader,
          seed: 123,
          debug_mode?: false,
          dataset_enricher: "MyApp::Ltr::MissingEnricher",
          label_transformer: nil,
          hit_ids_field: "query_response_hit_ids",
          dataset_builder: dataset_builder_config,
          modelling_dataset_path: "tmp/ltr/dataset.csv"
        )
      end

      it "raises a configuration error before any download" do
        expect {
          described_class.call(config_with_bad_enricher)
        }.to raise_error(Ltr::ConfigurationError, /Invalid dataset_enricher class/)

        expect(Ltr::DatasetAggregation::UbiDataLoader).not_to have_received(:call)
      end
    end

    context "when label transformer class is invalid" do
      let(:config_with_bad_transformer) do
        instance_double(
          Ltr::ConfigLoader,
          seed: 123,
          dataset_enricher: nil,
          label_transformer: "LtrGem::Missing",
          hit_ids_field: "query_response_hit_ids",
          dataset_builder: dataset_builder_config,
          modelling_dataset_path: "tmp/ltr/dataset.csv"
        )
      end

      it "raises a configuration error before any download" do
        expect {
          described_class.call(config_with_bad_transformer)
        }.to raise_error(Ltr::ConfigurationError, /Invalid label_transformer\.class 'LtrGem::Missing'/)

        expect(Ltr::DatasetAggregation::UbiDataLoader).not_to have_received(:call)
      end
    end

    context "when DatasetEnricher fails" do
      let(:error_message) { "Failed to enrich dataset" }
      let(:config_with_enricher) do
        instance_double(
          Ltr::ConfigLoader,
          seed: 123,
          debug_mode?: false,
          dataset_enricher: "MyApp::Ltr::DatasetEnricher",
          label_transformer: nil,
          hit_ids_field: "query_response_hit_ids",
          dataset_builder: dataset_builder_config,
          modelling_dataset_path: "tmp/ltr/dataset.csv"
        )
      end

      before do
        allow(Ltr::DatasetAggregation::UbiDataLoader).to receive(:call).and_return(mock_ubi_data)
        allow(MyApp::Ltr::DatasetEnricher).to receive(:call).and_raise(StandardError.new(error_message))
      end

      it "raises the error without calling DatasetSaver" do
        expect do
          described_class.call(config_with_enricher)
        end.to raise_error(StandardError, error_message)

        expect(Ltr::DatasetAggregation::UbiDataLoader).to have_received(:call)
        expect(Ltr::DatasetAggregation::DatasetBuilder).to have_received(:new).with(config_with_enricher, mock_ubi_data)
        expect(MyApp::Ltr::DatasetEnricher).to have_received(:call).with(mock_dataset, config: config_with_enricher)
        expect(Ltr::DatasetAggregation::DatasetSaver).not_to have_received(:call)
      end
    end

    context "when DatasetSaver fails" do
      let(:error_message) { "Failed to save dataset to S3" }

      before do
        allow(Ltr::DatasetAggregation::UbiDataLoader).to receive(:call).and_return(mock_ubi_data)
        allow(Ltr::DatasetAggregation::DatasetSaver).to receive(:call).and_raise(StandardError.new(error_message))
      end

      it "raises the error after calling all preceding services" do
        expect do
          described_class.call(config)
        end.to raise_error(StandardError, error_message)

        expect(Ltr::DatasetAggregation::UbiDataLoader).to have_received(:call)
        expect(Ltr::DatasetAggregation::DatasetBuilder).to have_received(:new).with(config, mock_ubi_data)
        expect(Ltr::DatasetAggregation::DatasetSaver).to have_received(:call).with(config, mock_dataset)
      end
    end

    context "when saving the dataset fails after an earlier run left a serving file" do
      include_context "tmp_file_helper"

      before do
        allow(config).to receive(:training).and_return("modelling_dataset_path" => config.modelling_dataset_path)
        allow(Ltr::DatasetAggregation::UbiDataLoader).to receive(:call).and_return(mock_ubi_data)
        allow(builder).to receive(:call).and_return(Rover::DataFrame.new([{ qid: 1, label: 0 }]))
        allow(Ltr::Features::TransformStore).to receive(:delete_dataset).and_call_original
        allow(Ltr::DatasetAggregation::DatasetSaver).to receive(:call).and_call_original
        write_file("tmp/ltr/dataset.serving.json", JSON.generate("feature_transforms" => [], "one_hot_columns" => ["old_column"]))
        FileUtils.mkdir_p("tmp/ltr/dataset.csv.gz")
      end

      it "leaves no serving file for deploy to read" do
        expect { described_class.call(config) }.to raise_error(Errno::EISDIR, /dataset\.csv\.gz/)

        expect { Ltr::Features::TransformStore.read_dataset(config) }.to raise_error(Ltr::ConfigurationError, /ltr:aggregate again/)
      end
    end

    context "when writing the serving file fails after an earlier run left one" do
      include_context "tmp_file_helper"

      before do
        allow(Ltr::DatasetAggregation::UbiDataLoader).to receive(:call).and_return(mock_ubi_data)
        allow(Ltr::Features::TransformStore).to receive(:delete_dataset).and_call_original
        allow(Ltr::Features::TransformStore).to receive(:write_dataset).and_raise(IOError, "disk full")
        write_file("tmp/ltr/dataset.serving.json", JSON.generate("feature_transforms" => [], "one_hot_columns" => ["old_column"]))
      end

      it "leaves no serving file for deploy to read" do
        expect { described_class.call(config) }.to raise_error(IOError, "disk full")

        expect { Ltr::Features::TransformStore.read_dataset(config) }.to raise_error(Ltr::ConfigurationError, /ltr:aggregate again/)
      end
    end
  end

  describe ".call after an earlier run left a serving file" do
    include_context "tmp_file_helper"

    before do
      allow(Ltr::DatasetAggregation::UbiDataLoader).to receive(:call).and_return(mock_ubi_data)
      allow(Ltr::Features::TransformStore).to receive(:write_dataset).and_call_original
      write_file("tmp/ltr/dataset.serving.json", JSON.generate("feature_transforms" => [], "one_hot_columns" => ["old_column"]))
    end

    it "replaces the old file" do
      described_class.call(config)

      expect(Ltr::Features::TransformStore.read_dataset(config))
        .to eq("feature_transforms" => feature_transform_steps, "one_hot_columns" => ["brand_acme"])
    end
  end

  describe ".call with the sqlite engine" do
    let(:dataset_builder_config) { { "aggregation_engine" => "sqlite" } }
    let(:staging) { instance_double(Ltr::DatasetAggregation::SqliteStaging, cleanup!: nil, log_failure_diagnostics: nil) }
    let(:read_sql) { "SELECT 1" }
    let(:aggregated_data) { Ltr::Data::RowStore.new }

    before do
      allow(Ltr::DatasetAggregation::SqliteStaging).to receive(:new).and_return(staging)
      allow(Ltr::DatasetAggregation::SqliteUbiDataLoader).to receive(:call)
      allow(Ltr::DatasetAggregation::SqliteAggregator).to receive(:call).and_return(read_sql)
      allow(Ltr::DatasetAggregation::AggregatedSqliteLoader).to receive(:call).and_return(aggregated_data)
      allow(Ltr::DatasetAggregation::DatasetFinalizer).to receive(:call).and_return(mock_dataset)
      allow(Ltr::DatasetAggregation::DatasetSaver).to receive(:call).and_return(true)
    end

    it "saves the steps and the one-hot column names the finalizer left on the context" do
      allow(Ltr::DatasetAggregation::DatasetFinalizer).to receive(:call) do |context, *|
        context.feature_transform_steps = feature_transform_steps
        context.one_hot_columns << "brand_acme"
        mock_dataset
      end

      described_class.call(config)

      expect(Ltr::Features::TransformStore).to have_received(:write_dataset).with(config, feature_transform_steps, ["brand_acme"], {})
    end

    it "runs the sqlite services instead of the ruby ones and cleans the staging up" do
      result = described_class.call(config)

      expect(result[:rows]).to eq(1)
      expect(Ltr::DatasetAggregation::SqliteUbiDataLoader).to have_received(:call).ordered
      expect(Ltr::DatasetAggregation::SqliteAggregator).to have_received(:call).ordered
      expect(Ltr::DatasetAggregation::AggregatedSqliteLoader).to have_received(:call).with(staging, "SELECT 1", instance_of(Ltr::DatasetAggregation::DatasetBuilder::Context)).ordered
      expect(Ltr::DatasetAggregation::DatasetFinalizer).to have_received(:call).ordered
      expect(Ltr::DatasetAggregation::DatasetSaver).to have_received(:call).with(config, mock_dataset).ordered
      expect(staging).to have_received(:cleanup!)

      expect(Ltr::DatasetAggregation::UbiDataLoader).not_to have_received(:call)
      expect(Ltr::DatasetAggregation::DatasetBuilder).not_to have_received(:new)
    end

    it "logs the failing phase, deletes the staging and re-raises unchanged" do
      error = StandardError.new("aggregation blew up")
      allow(Ltr::DatasetAggregation::SqliteAggregator).to receive(:call).and_raise(error)

      expect { described_class.call(config) }.to raise_error(error)

      expect(staging).to have_received(:log_failure_diagnostics).with(:aggregation, error)
      expect(staging).to have_received(:cleanup!)
      expect(Ltr::DatasetAggregation::DatasetSaver).not_to have_received(:call)
    end

    it "deletes the staging when the run is interrupted" do
      allow(Ltr::DatasetAggregation::SqliteUbiDataLoader).to receive(:call).and_raise(Interrupt)

      expect { described_class.call(config) }.to raise_error(Interrupt)

      expect(staging).to have_received(:log_failure_diagnostics).with(:download, instance_of(Interrupt))
      expect(staging).to have_received(:cleanup!)
    end

    it "logs the failing phase for a SystemExit and re-raises it" do
      allow(Ltr::DatasetAggregation::SqliteUbiDataLoader).to receive(:call).and_raise(SystemExit)

      expect { described_class.call(config) }.to raise_error(SystemExit)

      expect(staging).to have_received(:log_failure_diagnostics).with(:download, instance_of(SystemExit))
      expect(staging).to have_received(:cleanup!)
    end

    it "does not log a failure when the run succeeds inside an outer rescue block" do
      begin
        raise "outer"
      rescue
        described_class.call(config)
      end

      expect(staging).not_to have_received(:log_failure_diagnostics)
      expect(staging).to have_received(:cleanup!)
    end

    it "logs the failing phase when Timeout.timeout stops the run" do
      allow(Ltr::DatasetAggregation::SqliteAggregator).to receive(:call) { sleep 1 }

      expect { Timeout.timeout(0.01) { described_class.call(config) } }.to raise_error(Timeout::Error)

      expect(staging).to have_received(:log_failure_diagnostics).once.with(:aggregation, instance_of(Timeout::ExitException))
      expect(staging).to have_received(:cleanup!)
    end

    it "does not log a failure when a throw leaves the run inside an outer rescue block" do
      allow(Ltr::DatasetAggregation::SqliteAggregator).to receive(:call) { throw :stop_run }

      begin
        raise "outer"
      rescue
        catch(:stop_run) { described_class.call(config) }
      end

      expect(staging).not_to have_received(:log_failure_diagnostics)
      expect(staging).to have_received(:cleanup!)
    end
  end

  describe ".call with the real finalizer and a doc that has no train rows" do
    include_context "tmp_file_helper"

    let(:dataset_builder_config) do
      {
        "aggregation_engine" => "sqlite",
        "min_documents_per_query" => 2,
        "should_shuffle_data" => false,
        "split_ratios" => { "train" => 0.5, "val" => 0.0, "test" => 0.5 },
        "conversion_rate_targets" => [{ "name" => "ctr", "numerator" => "view_count", "weight" => 1.0, "nu" => 10.0 }],
      }
    end
    let(:feature_transformations) { {} }
    let(:config) do
      instance_double(
        Ltr::ConfigLoader,
        seed: 123,
        debug_mode?: false,
        dataset_enricher: nil,
        label_transformer: nil,
        hit_ids_field: "query_response_hit_ids",
        query_id_field: "query_id",
        doc_id_field: "product_id",
        dataset_builder: dataset_builder_config,
        modelling_dataset_path: "tmp/ltr/dataset.csv",
        training: { "modelling_dataset_path" => "tmp/ltr/dataset.csv" },
        label_transformer_settings: {},
        feature_engineering: [],
        feature_transformations: feature_transformations,
        all_features: ["view_count"],
        custom_filters: nil
      )
    end
    let(:rows) do
      [
        { qid: 0, user_query: "shoes", product_id: "a", query_length_tokens: 1, original_position: 1, impression_count: 10, view_count: 2, bm25_fields_matched: 0 },
        { qid: 0, user_query: "shoes", product_id: "b", query_length_tokens: 1, original_position: 2, impression_count: 10, view_count: 0, bm25_fields_matched: 0 },
        { qid: 1, user_query: "hats", product_id: "a", query_length_tokens: 1, original_position: 1, impression_count: 10, view_count: 5, bm25_fields_matched: 0 },
        { qid: 1, user_query: "hats", product_id: "c", query_length_tokens: 1, original_position: 2, impression_count: 10, view_count: 3, bm25_fields_matched: 0 },
      ]
    end
    let(:staging) { instance_double(Ltr::DatasetAggregation::SqliteStaging, cleanup!: nil, log_failure_diagnostics: nil) }

    before do
      allow(Ltr::DatasetAggregation::SqliteStaging).to receive(:new).and_return(staging)
      allow(Ltr::DatasetAggregation::SqliteUbiDataLoader).to receive(:call)
      allow(Ltr::DatasetAggregation::SqliteAggregator).to receive(:call).and_return("SELECT 1")
      allow(Ltr::DatasetAggregation::AggregatedSqliteLoader).to receive(:call) { Ltr::Data::RowStore.from_rows(rows.map(&:dup)) }
      allow(Ltr::Features::TransformStore).to receive(:write_dataset).and_call_original
      allow(Ltr::Features::TransformStore).to receive(:delete_dataset).and_call_original
      allow(Ltr::DatasetAggregation::DatasetSaver).to receive(:call).and_call_original
    end

    def saved_csv
      Zlib.gunzip(File.binread("tmp/ltr/dataset.csv.gz"))
    end

    def saved_fallback
      JSON.parse(File.read("tmp/ltr/dataset.serving.json")).fetch("fallback_feature_totals")
    end

    context "with log1p on a count" do
      let(:feature_transformations) { { "log1p" => ["view_count"] } }

      it "saves the transformed val and test total of the doc under the serving file key and leaves the CSV unchanged" do
        described_class.call(config)

        expect(saved_fallback).to eq("c" => { "view_count" => Math.log(3 + 1) })
        csv = CSV.parse(saved_csv, headers: true)
        expect(csv.headers).not_to include("fallback_feature_totals")
        expect(csv.map { |row| [row["product_id"], row["view_count"]] })
          .to match_array([["a", Math.log(3).to_s], ["b", "0.0"], ["a", Math.log(3).to_s], ["c", "NaN"]])
      end
    end

    context "with z_score on a count" do
      let(:feature_transformations) { { "z_score" => ["view_count"] } }

      it "puts the val and test total of the doc on the z scale of the CSV values" do
        described_class.call(config)

        expect(saved_fallback["c"]["view_count"]).to be_within(1e-12).of(5 / Math.sqrt(8))
      end
    end
  end
end
