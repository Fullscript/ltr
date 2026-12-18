# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::DatasetBuilder do
  let(:default_rate_targets) do
    [
      { "name" => "cvr", "numerator" => "purchase_count", "weight" => 1.0, "nu" => 1.0 },
      { "name" => "ctr", "numerator" => "view_count", "weight" => 0.1, "nu" => 1.0 },
    ]
  end

  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      seed: 123,
      debug_mode?: false,
      hit_ids_field: "query_response_hit_ids",
      query_id_field: "query_id",
      doc_id_field: "product_id",
      dataset_builder: {
        "split_ratios" => { "train" => 0.8, "val" => 0.0, "test" => 0.2 },
        "should_shuffle_data" => false,
        "label_quantiles" => 4,
        "min_documents_per_query" => 2,
        "conversion_rate_targets" => default_rate_targets,
      },
      hyperparameters: {},
      label_transformer: nil,
      feature_engineering: [],
      feature_transformations: {}
    )
  end
  let(:base_time) { Time.utc(2025, 1, 1, 0, 0) }

  describe ".call" do
    context "with simulated UBI data" do
      before do
        allow(Rover::DataFrame).to receive(:new) do |data|
          mock_df = Object.new

          def mock_df.rows
            return @data if @data.is_a?(Array)

            column_names = @data.keys
            row_count = @data.values.first.length
            (0...row_count).map do |index|
              column_names.to_h { |key| [key, @data[key][index]] }
            end
          end

          def mock_df.length
            rows.length
          end

          def mock_df.count
            length
          end

          def mock_df.keys
            return @data.keys if @data.is_a?(Hash)

            @data.first&.keys || []
          end

          def mock_df.select(&block)
            rows.select(&block)
          end

          def mock_df.first
            rows.first
          end

          def mock_df.to_csv
            "csv,data"
          end

          def mock_df.find(&block)
            rows.find(&block)
          end

          def mock_df.each(&block)
            return enum_for(:each) unless block_given?

            rows.each(&block)
          end

          mock_df.instance_variable_set(:@data, data)
          mock_df
        end
      end

      it "aggregates cleaned user queries" do
        queries = [
          { "query_id" => "q1", "user_query" => "query1", "timestamp" => base_time, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.90 }, "prodB" => { "bm25_name" => 0.50 } } }, "query_response_hit_ids" => %w[prodA prodB] },
          { "query_id" => "q2", "user_query" => "QUERY1", "timestamp" => base_time + 1, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.90 }, "prodB" => { "bm25_name" => 0.40 } } }, "query_response_hit_ids" => %w[prodA prodB] },
        ]
        events = [
          { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodB" } },
          { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
        ]
        ubi_data = { queries: queries, events: events }

        dataset = Ltr::DatasetAggregation::DatasetBuilder.call(config, ubi_data)

        training_data = dataset.select { |row| row[:split] == "train" }
        testing_data = dataset.select { |row| row[:split] == "test" }
        expect(training_data.size).to eq(2)
        expect(testing_data.size).to eq(0)
        expect(training_data.first[:user_query]).to eq("query1")
      end

      context "with SqrtLabelTransformer configured" do
        it "applies sqrt transformation to labels" do
          config_with_sqrt = instance_double(
            Ltr::ConfigLoader,
            seed: 123,
            debug_mode?: false,
            hit_ids_field: "query_response_hit_ids",
            query_id_field: "query_id",
            doc_id_field: "product_id",
            dataset_builder: {
              "split_ratios" => { "train" => 0.8, "val" => 0.0, "test" => 0.2 },
              "should_shuffle_data" => false,
              "min_documents_per_query" => 2,
              "conversion_rate_targets" => default_rate_targets,
            },
            hyperparameters: {},
            label_transformer: "Ltr::DatasetAggregation::SqrtLabelTransformer",
            feature_engineering: [],
            feature_transformations: {}
          )

          queries = [
            { "query_id" => "q1", "user_query" => "query1", "timestamp" => base_time, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.90 }, "prodB" => { "bm25_name" => 0.40 } } }, "query_response_hit_ids" => %w[prodA prodB] },
          ]
          events = [
            { "query_id" => "q1", "action_name" => "purchase", "event_attributes" => { "product_id" => "prodA" } },
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodB" } },
          ]
          ubi_data = { queries: queries, events: events }

          dataset = Ltr::DatasetAggregation::DatasetBuilder.call(config_with_sqrt, ubi_data)

          training_data = dataset.select { |row| row[:split] == "train" }
          prod_a_row = training_data.find { |row| row[:product_id] == "prodA" }
          prod_b_row = training_data.find { |row| row[:product_id] == "prodB" }

          expect(prod_a_row[:raw_label]).to be_within(0.0001).of(0.775)
          expect(prod_a_row[:label]).to be_within(0.0001).of(Math.sqrt(0.775))

          expect(prod_b_row[:raw_label]).to be_within(0.0001).of(0.325)
          expect(prod_b_row[:label]).to be_within(0.0001).of(Math.sqrt(0.325))
        end
      end

      it "derives cascade_actions from a rate's denominator as well as its numerator" do
        config_with_custom_denominator = instance_double(
          Ltr::ConfigLoader,
          seed: 123,
          debug_mode?: false,
          hit_ids_field: "query_response_hit_ids",
          query_id_field: "query_id",
          doc_id_field: "product_id",
          dataset_builder: {
            "split_ratios" => { "train" => 0.8, "val" => 0.0, "test" => 0.2 },
            "should_shuffle_data" => false,
            "min_documents_per_query" => 2,
            "conversion_rate_targets" => [
              { "name" => "custom_cvr", "numerator" => "purchase_count", "denominator" => "view_count", "weight" => 1.0, "nu" => 1.0 },
            ],
          },
          hyperparameters: {},
          label_transformer: nil,
          feature_engineering: [],
          feature_transformations: {}
        )
        queries = [
          { "query_id" => "q1", "user_query" => "query1", "timestamp" => base_time, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.90 }, "prodB" => { "bm25_name" => 0.80 } } }, "query_response_hit_ids" => %w[prodA prodB] },
        ]
        events = [
          { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q1", "action_name" => "purchase", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodB" } },
        ]
        ubi_data = { queries: queries, events: events }

        dataset = Ltr::DatasetAggregation::DatasetBuilder.call(config_with_custom_denominator, ubi_data)

        expect(dataset.count).to eq(2)
        expect(dataset.select { true }.pluck(:product_id)).to contain_exactly("prodA", "prodB")
      end

      it "debug_mode keeps _count columns at their per-(qid, doc) grain instead of BehaviouralFeatureBuilder's cross-query sum" do
        config_with_debug = instance_double(
          Ltr::ConfigLoader,
          seed: 123,
          debug_mode?: true,
          hit_ids_field: "query_response_hit_ids",
          query_id_field: "query_id",
          doc_id_field: "product_id",
          dataset_builder: {
            "split_ratios" => { "train" => 1.0, "val" => 0.0, "test" => 0.0 },
            "should_shuffle_data" => false,
            "min_documents_per_query" => 2,
            "debug_mode" => true,
            "conversion_rate_targets" => default_rate_targets,
          },
          hyperparameters: {},
          label_transformer: nil,
          feature_engineering: [],
          feature_transformations: {}
        )
        queries = [
          { "query_id" => "q1", "user_query" => "query one", "timestamp" => base_time, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.90 }, "prodB" => { "bm25_name" => 0.80 } } }, "query_response_hit_ids" => %w[prodA prodB] },
          { "query_id" => "q2", "user_query" => "query two", "timestamp" => base_time + 1, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.70 }, "prodC" => { "bm25_name" => 0.60 } } }, "query_response_hit_ids" => %w[prodA prodC] },
        ]
        events = [
          { "query_id" => "q1", "action_name" => "purchase", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodB" } },
          { "query_id" => "q2", "action_name" => "purchase", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodC" } },
        ]
        ubi_data = { queries: queries, events: events }

        dataset = Ltr::DatasetAggregation::DatasetBuilder.call(config_with_debug, ubi_data)
        rows = dataset.select { true }

        prod_a_rows = rows.select { |row| row[:product_id] == "prodA" }
        expect(prod_a_rows.length).to eq(2)
        expect(prod_a_rows.map { |row| row[:purchase_count] }).to all(eq(1))
        expect(rows.first.keys).to include(:impression_count)
      end

      it "drops impression_count when debug_mode is off, since the counts beside it are no longer at its grain" do
        queries = [
          { "query_id" => "q1", "user_query" => "query one", "timestamp" => base_time, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.90 }, "prodB" => { "bm25_name" => 0.80 } } }, "query_response_hit_ids" => %w[prodA prodB] },
        ]
        events = [
          { "query_id" => "q1", "action_name" => "purchase", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodB" } },
        ]

        dataset = Ltr::DatasetAggregation::DatasetBuilder.call(config, { queries: queries, events: events })

        columns = dataset.select { true }.first.keys
        expect(columns).not_to include(:impression_count)
        expect(columns).to include(:purchase_count)
      end

      it "keeps impression_count available to BehaviouralFeatureBuilder before dropping it" do
        config_with_examination_rate = instance_double(
          Ltr::ConfigLoader,
          seed: 123,
          debug_mode?: false,
          hit_ids_field: "query_response_hit_ids",
          query_id_field: "query_id",
          doc_id_field: "product_id",
          dataset_builder: {
            "split_ratios" => { "train" => 1.0, "val" => 0.0, "test" => 0.0 },
            "should_shuffle_data" => false,
            "min_documents_per_query" => 2,
            "conversion_rate_targets" => default_rate_targets,
            "conversion_features" => [
              { "name" => "examination_view_rate", "numerator" => "view_count", "denominator" => "impression_count" },
            ],
          },
          hyperparameters: {},
          label_transformer: nil,
          feature_engineering: [],
          feature_transformations: {}
        )
        queries = [
          { "query_id" => "q1", "user_query" => "query one", "timestamp" => base_time, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.90 }, "prodB" => { "bm25_name" => 0.80 } } }, "query_response_hit_ids" => %w[prodA prodB] },
          { "query_id" => "q2", "user_query" => "query two", "timestamp" => base_time + 1, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.70 }, "prodC" => { "bm25_name" => 0.60 } } }, "query_response_hit_ids" => %w[prodA prodC] },
        ]
        events = [
          { "query_id" => "q1", "action_name" => "purchase", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodB" } },
          { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodC" } },
        ]

        dataset = Ltr::DatasetAggregation::DatasetBuilder.call(config_with_examination_rate, { queries: queries, events: events })
        rows = dataset.select { true }

        expect(rows.first.keys).not_to include(:impression_count)
        prod_a_rows = rows.select { |row| row[:product_id] == "prodA" }
        expect(prod_a_rows.length).to eq(2)
        expect(prod_a_rows.map { |row| row[:examination_view_rate] }).to all(eq(0.5))
      end

      it "debug_mode warns that the dataset is not suitable for training" do
        config_with_debug = instance_double(
          Ltr::ConfigLoader,
          seed: 123,
          debug_mode?: true,
          hit_ids_field: "query_response_hit_ids",
          query_id_field: "query_id",
          doc_id_field: "product_id",
          dataset_builder: {
            "split_ratios" => { "train" => 1.0, "val" => 0.0, "test" => 0.0 },
            "should_shuffle_data" => false,
            "min_documents_per_query" => 2,
            "debug_mode" => true,
            "conversion_rate_targets" => default_rate_targets,
            "conversion_features" => [
              { "name" => "purchase_conversion", "numerator" => "purchase_count", "denominator" => "view_count" },
            ],
          },
          hyperparameters: {},
          label_transformer: nil,
          feature_engineering: [],
          feature_transformations: {}
        )
        queries = [
          { "query_id" => "q1", "user_query" => "query one", "timestamp" => base_time, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.90 }, "prodB" => { "bm25_name" => 0.80 } } }, "query_response_hit_ids" => %w[prodA prodB] },
        ]
        events = [
          { "query_id" => "q1", "action_name" => "purchase", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodB" } },
        ]

        expect(Ltr.config.logger).to receive(:warn).with(/NOT training.*purchase_conversion/m)

        Ltr::DatasetAggregation::DatasetBuilder.call(config_with_debug, { queries: queries, events: events })
      end

      it "raises when conversion_rate_targets is not provided" do
        empty_targets_config = instance_double(
          Ltr::ConfigLoader,
          seed: 123,
          debug_mode?: false,
          hit_ids_field: "query_response_hit_ids",
          query_id_field: "query_id",
          doc_id_field: "product_id",
          dataset_builder: {
            "split_ratios" => { "train" => 0.8, "val" => 0.0, "test" => 0.2 },
            "should_shuffle_data" => false,
            "conversion_rate_targets" => [],
          },
          hyperparameters: {},
          label_transformer: nil,
          feature_engineering: [],
          feature_transformations: {}
        )
        queries = [
          { "query_id" => "q1", "user_query" => "query1", "timestamp" => base_time, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.90 } } }, "query_response_hit_ids" => %w[prodA] },
        ]
        events = [
          { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
        ]
        ubi_data = { queries: queries, events: events }

        expect do
          Ltr::DatasetAggregation::DatasetBuilder.call(empty_targets_config, ubi_data)
        end.to raise_error(ArgumentError, /Conversion rate targets must be a non-empty array/)
      end

      it "defaults a configured numerator column to 0 when no such action occurred anywhere in the dataset" do
        config_with_sparse_action = instance_double(
          Ltr::ConfigLoader,
          seed: 123,
          debug_mode?: false,
          hit_ids_field: "query_response_hit_ids",
          query_id_field: "query_id",
          doc_id_field: "product_id",
          dataset_builder: {
            "split_ratios" => { "train" => 0.8, "val" => 0.0, "test" => 0.2 },
            "should_shuffle_data" => false,
            "min_documents_per_query" => 2,
            "conversion_rate_targets" => [
              { "name" => "cvr", "numerator" => "purchase_count", "weight" => 1.0, "nu" => 1.0 },
              { "name" => "atcr", "numerator" => "add_to_cart_count", "weight" => 1.0, "nu" => 1.0 },
            ],
          },
          hyperparameters: {},
          label_transformer: nil,
          feature_engineering: [],
          feature_transformations: {}
        )
        queries_data = [{ "query_id" => "q1", "user_query" => "query1", "timestamp" => base_time, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.90 }, "prodB" => { "bm25_name" => 0.80 } } }, "query_response_hit_ids" => %w[prodA prodB] }]
        events_data = [
          { "query_id" => "q1", "action_name" => "purchase", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q1", "action_name" => "purchase", "event_attributes" => { "product_id" => "prodB" } },
        ]

        dataset = Ltr::DatasetAggregation::DatasetBuilder.call(config_with_sparse_action, { queries: queries_data, events: events_data })

        expect(dataset.count).to eq(2)
        expect(dataset.select { true }.pluck(:add_to_cart_count).uniq).to eq([0])
      end

      it "returns the most recent scores per product result" do
        queries = [
          { "query_id" => "q1", "user_query" => "query1", "timestamp" => base_time, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.90 }, "prodB" => { "bm25_name" => 0.70 } } }, "query_response_hit_ids" => %w[prodA prodB] },
          { "query_id" => "q2", "user_query" => "query1", "timestamp" => base_time + 1, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.95 }, "prodB" => { "bm25_name" => 0.65 } } }, "query_response_hit_ids" => %w[prodA prodB] },
        ]
        events = [
          { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodB" } },
        ]
        ubi_data = { queries: queries, events: events }

        dataset = Ltr::DatasetAggregation::DatasetBuilder.call(config, ubi_data)

        training_data = dataset.select { |row| row[:split] == "train" }
        expect(training_data.size).to eq(2)
        prod_a_row = training_data.find { |row| row[:product_id] == "prodA" }
        expect(prod_a_row[:bm25_name]).to eq(0.95)
        expect(prod_a_row[:original_position]).to eq(1)
        expect(prod_a_row[:query_length_tokens]).to eq(1)
        expect(prod_a_row[:bm25_fields_matched]).to eq(1)
      end

      it "counts unique bm25 field families with non-zero scores" do
        queries = [
          { "query_id" => "q1", "user_query" => "query1", "timestamp" => base_time, "query_attributes" => { "scores" => {
            "prodA" => { "bm25_name" => 0.95, "bm25_name_simple" => 0.80, "bm25_name_lowercase_keyword" => 0.60, "bm25_description" => 0.50, "bm25_description_generic_token" => 0.30, "bm25_ingredient" => 0.0, "bm25_identifiers" => 3.0, "cosine_similarity" => 0.8 },
            "prodB" => { "bm25_name" => 0.70, "bm25_name_simple" => 0.40, "bm25_description" => 0.0, "bm25_ingredient" => 0.30, "bm25_identifiers" => 0.0, "cosine_similarity" => 0.5 },
          } }, "query_response_hit_ids" => %w[prodA prodB] },
        ]
        events = [
          { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodB" } },
        ]
        ubi_data = { queries: queries, events: events }

        dataset = Ltr::DatasetAggregation::DatasetBuilder.call(config, ubi_data)

        training_data = dataset.select { |row| row[:split] == "train" }
        prod_a_row = training_data.find { |row| row[:product_id] == "prodA" }
        prod_b_row = training_data.find { |row| row[:product_id] == "prodB" }

        expect(prod_a_row[:bm25_fields_matched]).to eq(3)
        expect(prod_b_row[:bm25_fields_matched]).to eq(2)
      end

      it "returns all scores in scores" do
        queries = [
          { "query_id" => "q1", "user_query" => "query1", "timestamp" => base_time, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.90, "bm25_description" => 0.50, "random_score" => 0.10, "abc" => 0.20 }, "prodB" => { "bm25_name" => 0.70 } } }, "query_response_hit_ids" => %w[prodA prodB] },
          { "query_id" => "q2", "user_query" => "query2", "timestamp" => base_time + 1, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.95, "vector_score" => 0.20, "total_score" => 0.30, "def" => 0.40 }, "prodC" => { "bm25_name" => 0.60 } } }, "query_response_hit_ids" => %w[prodA prodC] },
        ]
        events = [
          { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodB" } },
          { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodC" } },
        ]
        ubi_data = { queries: queries, events: events }

        dataset = Ltr::DatasetAggregation::DatasetBuilder.call(config, ubi_data)

        training_data = dataset.select { |row| row[:split] == "train" }
        expect(training_data.size).to eq(4)

        prod_a_query1 = training_data.find { |row| row[:user_query] == "query1" && row[:product_id] == "prodA" }
        expect(prod_a_query1[:bm25_name]).to eq(0.90)
        expect(prod_a_query1[:bm25_description]).to eq(0.50)
        expect(prod_a_query1[:random_score]).to eq(0.10)
        expect(prod_a_query1[:abc]).to eq(0.20)

        prod_a_query2 = training_data.find { |row| row[:user_query] == "query2" && row[:product_id] == "prodA" }
        expect(prod_a_query2[:bm25_name]).to eq(0.95)
        expect(prod_a_query2[:vector_score]).to eq(0.20)
        expect(prod_a_query2[:total_score]).to eq(0.30)
        expect(prod_a_query2[:def]).to eq(0.40)
      end

      it "splits data into training and testing sets" do
        queries = [
          { "query_id" => "q1", "user_query" => "query1", "timestamp" => base_time, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.90 }, "prodB" => { "bm25_name" => 0.80 } } }, "query_response_hit_ids" => %w[prodA prodB] },
          { "query_id" => "q2", "user_query" => "query2", "timestamp" => base_time + 1, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.95 }, "prodC" => { "bm25_name" => 0.85 } } }, "query_response_hit_ids" => %w[prodA prodC] },
        ]
        events = [
          { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodB" } },
          { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodC" } },
        ]
        ubi_data = { queries: queries, events: events }

        split_half_config = instance_double(
          Ltr::ConfigLoader,
          seed: 123,
          debug_mode?: false,
          hit_ids_field: "query_response_hit_ids",
          query_id_field: "query_id",
          doc_id_field: "product_id",
          dataset_builder: config.dataset_builder.merge("split_ratios" => { "train" => 0.5, "val" => 0.0, "test" => 0.5 }),
          hyperparameters: {},
          label_transformer: nil,
          feature_engineering: [],
          feature_transformations: {}
        )

        dataset = Ltr::DatasetAggregation::DatasetBuilder.call(split_half_config, ubi_data)

        training_data = dataset.select { |row| row[:split] == "train" }
        testing_data = dataset.select { |row| row[:split] == "test" }
        expect(training_data.size).to eq(2)
        expect(testing_data.size).to eq(2)
        expect(training_data.pluck(:user_query).uniq).to eq(["query1"])
        expect(testing_data.pluck(:user_query).uniq).to eq(["query2"])
      end

      it "splits data three ways when split_ratios are configured" do
        split_config = instance_double(
          Ltr::ConfigLoader,
          seed: 123,
          debug_mode?: false,
          hit_ids_field: "query_response_hit_ids",
          query_id_field: "query_id",
          doc_id_field: "product_id",
          dataset_builder: config.dataset_builder.merge(
            "split_ratios" => { "train" => 0.5, "val" => 0.25, "test" => 0.25 }
          ),
          hyperparameters: {},
          label_transformer: nil,
          feature_engineering: [],
          feature_transformations: {}
        )

        queries = (1..4).map do |index|
          {
            "query_id" => "q#{index}",
            "user_query" => "query#{index}",
            "timestamp" => base_time + index,
            "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.9 }, "prodB" => { "bm25_name" => 0.8 } } },
            "query_response_hit_ids" => %w[prodA prodB],
          }
        end
        events = (1..4).flat_map do |index|
          %w[prodA prodB].map do |product_id|
            { "query_id" => "q#{index}", "action_name" => "view", "event_attributes" => { "product_id" => product_id } }
          end
        end

        dataset = Ltr::DatasetAggregation::DatasetBuilder.call(split_config, { queries: queries, events: events })

        queries_per_split = Ltr::Data::Splits::NAMES.to_h do |split|
          [split, dataset.select { |row| row[:split] == split }.pluck(:user_query).uniq]
        end
        expect(queries_per_split).to eq(
          "train" => %w[query1 query2],
          "val" => %w[query3],
          "test" => %w[query4]
        )
      end

      it "warns when the ratios round a non-zero split down to no queries" do
        split_config = instance_double(
          Ltr::ConfigLoader,
          seed: 123,
          debug_mode?: false,
          hit_ids_field: "query_response_hit_ids",
          query_id_field: "query_id",
          doc_id_field: "product_id",
          dataset_builder: config.dataset_builder.merge(
            "split_ratios" => { "train" => 0.8, "val" => 0.05, "test" => 0.15 }
          ),
          hyperparameters: {},
          label_transformer: nil,
          feature_engineering: [],
          feature_transformations: {}
        )

        queries = (1..4).map do |index|
          {
            "query_id" => "q#{index}",
            "user_query" => "query#{index}",
            "timestamp" => base_time + index,
            "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.9 }, "prodB" => { "bm25_name" => 0.8 } } },
            "query_response_hit_ids" => %w[prodA prodB],
          }
        end
        events = (1..4).flat_map do |index|
          %w[prodA prodB].map do |product_id|
            { "query_id" => "q#{index}", "action_name" => "view", "event_attributes" => { "product_id" => product_id } }
          end
        end
        allow(Ltr.config.logger).to receive(:warn)

        dataset = Ltr::DatasetAggregation::DatasetBuilder.call(split_config, { queries: queries, events: events })

        expect(dataset.select { |row| row[:split] == "val" }.size).to eq(0)
        expect(Ltr.config.logger).to have_received(:warn).with(/val got none/)
      end

      it "sums popularity scores across the train instances of the same document" do
        queries = [
          { "query_id" => "q1", "user_query" => "query1", "timestamp" => base_time, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.90 }, "prodB" => { "bm25_name" => 0.80 } } }, "query_response_hit_ids" => %w[prodA prodB] },
          { "query_id" => "q2", "user_query" => "query2", "timestamp" => base_time + 1, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.85 }, "prodC" => { "bm25_name" => 0.75 } } }, "query_response_hit_ids" => %w[prodA prodC] },
          { "query_id" => "q3", "user_query" => "query3", "timestamp" => base_time + 2, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.95 }, "prodD" => { "bm25_name" => 0.65 } } }, "query_response_hit_ids" => %w[prodA prodD] },
        ]
        events = [
          { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q2", "action_name" => "purchase", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodC" } },
          { "query_id" => "q3", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q3", "action_name" => "purchase", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q1", "action_name" => "purchase", "event_attributes" => { "product_id" => "prodB" } },
          { "query_id" => "q3", "action_name" => "view", "event_attributes" => { "product_id" => "prodD" } },
        ]
        ubi_data = { queries: queries, events: events }

        dataset = Ltr::DatasetAggregation::DatasetBuilder.call(config, ubi_data)

        prod_a_rows = dataset.select { |row| row[:product_id] == "prodA" }
        expected_prod_a_view_count = 1
        expected_prod_a_purchase_count = 1
        prod_a_rows.each do |row|
          expect(row[:view_count]).to eq(expected_prod_a_view_count)
          expect(row[:purchase_count]).to eq(expected_prod_a_purchase_count)
        end

        prod_b_row = dataset.find { |row| row[:product_id] == "prodB" }
        expect(prod_b_row[:view_count]).to eq(0)
        expect(prod_b_row[:purchase_count]).to eq(1)

        prod_c_row = dataset.find { |row| row[:product_id] == "prodC" }
        expect(prod_c_row[:view_count]).to eq(1)
        expect(prod_c_row[:purchase_count]).to eq(0)
      end

      context "with queries in the val and test splits" do
        let(:split_config) do
          instance_double(
            Ltr::ConfigLoader,
            seed: 123,
            debug_mode?: false,
            hit_ids_field: "query_response_hit_ids",
            query_id_field: "query_id",
            doc_id_field: "product_id",
            dataset_builder: config.dataset_builder.merge(
              "split_ratios" => { "train" => 0.5, "val" => 0.25, "test" => 0.25 },
              "conversion_features" => conversion_features
            ),
            hyperparameters: {},
            label_transformer: nil,
            feature_engineering: [],
            feature_transformations: {}
          )
        end
        let(:conversion_features) do
          [{ "name" => "purchase_conversion", "numerator" => "purchase_count", "denominator" => "view_count" }]
        end
        let(:queries) do
          { 1 => "prodB", 2 => "prodC", 3 => "prodD", 4 => "prodE" }.map do |index, other_product|
            {
              "query_id" => "q#{index}",
              "user_query" => "query#{index}",
              "timestamp" => base_time + index,
              "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.9 }, other_product => { "bm25_name" => 0.8 } } },
              "query_response_hit_ids" => ["prodA", other_product],
            }
          end
        end
        let(:events) do
          views = (1..4).flat_map do |index|
            ["prodA", queries[index - 1]["query_response_hit_ids"].last].map do |product_id|
              { "query_id" => "q#{index}", "action_name" => "view", "event_attributes" => { "product_id" => product_id } }
            end
          end
          views + [{ "query_id" => "q4", "action_name" => "purchase", "event_attributes" => { "product_id" => "prodA" } }]
        end
        let(:dataset) { Ltr::DatasetAggregation::DatasetBuilder.call(split_config, { queries: queries, events: events }) }

        it "builds the behavioural counts and rates from the train rows only" do
          prod_a_rows = dataset.select { |row| row[:product_id] == "prodA" }

          expect(prod_a_rows.pluck(:split)).to contain_exactly("train", "train", "val", "test")
          expect(prod_a_rows.pluck(:view_count)).to all(eq(2))
          expect(prod_a_rows.pluck(:purchase_count)).to all(eq(0))
          expect(prod_a_rows.pluck(:purchase_conversion)).to all(eq(0.0))
        end

        it "leaves the counts and rates of a doc with no train rows missing" do
          prod_e_row = dataset.find { |row| row[:product_id] == "prodE" }

          expect(prod_e_row[:split]).to eq("test")
          expect(prod_e_row[:view_count]).to be_nil
          expect(prod_e_row[:purchase_count]).to be_nil
          expect(prod_e_row[:purchase_conversion]).to be_nil
        end

        context "when no train doc has a denominator above 0" do
          let(:conversion_features) do
            [{ "name" => "views_per_purchase", "numerator" => "view_count", "denominator" => "purchase_count" }]
          end

          it "still creates the conversion column with missing values" do
            prod_a_row = dataset.find { |row| row[:product_id] == "prodA" }

            expect(prod_a_row.key?(:views_per_purchase)).to be(true)
            expect(prod_a_row[:views_per_purchase]).to be_nil
          end
        end
      end

      it "computes conversion rate features from config" do
        config_with_conversion = instance_double(
          Ltr::ConfigLoader,
          seed: 123,
          debug_mode?: false,
          hit_ids_field: "query_response_hit_ids",
          query_id_field: "query_id",
          doc_id_field: "product_id",
          dataset_builder: {
            "split_ratios" => { "train" => 1.0, "val" => 0.0, "test" => 0.0 },
            "should_shuffle_data" => false,
            "min_documents_per_query" => 2,
            "conversion_features" => [
              { "name" => "purchase_conversion", "numerator" => "purchase_count", "denominator" => "view_count" },
            ],
            "conversion_rate_targets" => default_rate_targets,
          },
          hyperparameters: {},
          label_transformer: nil,
          feature_engineering: [],
          feature_transformations: {}
        )

        queries = [
          { "query_id" => "q1", "user_query" => "query1", "timestamp" => base_time, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.90 }, "prodB" => { "bm25_name" => 0.80 } } }, "query_response_hit_ids" => %w[prodA prodB] },
          { "query_id" => "q2", "user_query" => "query2", "timestamp" => base_time + 1, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.85 }, "prodC" => { "bm25_name" => 0.75 } } }, "query_response_hit_ids" => %w[prodA prodC] },
          { "query_id" => "q3", "user_query" => "query3", "timestamp" => base_time + 2, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.95 }, "prodD" => { "bm25_name" => 0.65 } } }, "query_response_hit_ids" => %w[prodA prodD] },
        ]
        events = [
          { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q2", "action_name" => "purchase", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodC" } },
          { "query_id" => "q3", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q3", "action_name" => "purchase", "event_attributes" => { "product_id" => "prodA" } },
          { "query_id" => "q1", "action_name" => "purchase", "event_attributes" => { "product_id" => "prodB" } },
          { "query_id" => "q3", "action_name" => "view", "event_attributes" => { "product_id" => "prodD" } },
        ]
        ubi_data = { queries: queries, events: events }

        dataset = Ltr::DatasetAggregation::DatasetBuilder.call(config_with_conversion, ubi_data)

        prod_a_row = dataset.find { |row| row[:product_id] == "prodA" }
        expect(prod_a_row[:purchase_conversion]).to be_within(0.001).of(1.0)

        prod_b_row = dataset.find { |row| row[:product_id] == "prodB" }
        expect(prod_b_row[:purchase_conversion]).to be_nil

        prod_d_row = dataset.find { |row| row[:product_id] == "prodD" }
        expect(prod_d_row[:purchase_conversion]).to eq(0.0)
      end

      context "with additional_qid_fields" do
        it "assigns qids based on user_query and additional field values" do
          config_with_additional_qid = instance_double(
            Ltr::ConfigLoader,
            seed: 123,
            debug_mode?: false,
            hit_ids_field: "query_response_hit_ids",
            query_id_field: "query_id",
            doc_id_field: "product_id",
            dataset_builder: {
              "split_ratios" => { "train" => 1.0, "val" => 0.0, "test" => 0.0 },
              "should_shuffle_data" => false,
              "min_documents_per_query" => 2,
              "additional_qid_fields" => ["query_type"],
              "conversion_rate_targets" => [{ "name" => "ctr", "numerator" => "view_count", "weight" => 1.0, "nu" => 1.0 }],
            },
            hyperparameters: {},
            label_transformer: nil,
            feature_engineering: [],
            feature_transformations: {}
          )

          queries = [
            { "query_id" => "q1", "user_query" => "vitamin c", "timestamp" => base_time, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.90, "query_type" => "ingredient" }, "prodB" => { "bm25_name" => 0.70, "query_type" => "ingredient" } } }, "query_response_hit_ids" => %w[prodA prodB] },
            { "query_id" => "q2", "user_query" => "vitamin c", "timestamp" => base_time + 1, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.85, "query_type" => "ingredient" }, "prodB" => { "bm25_name" => 0.60, "query_type" => "ingredient" } } }, "query_response_hit_ids" => %w[prodA prodB] },
            { "query_id" => "q3", "user_query" => "vitamin c", "timestamp" => base_time + 2, "query_attributes" => { "scores" => { "prodB" => { "bm25_name" => 0.80, "query_type" => "freehand" }, "prodC" => { "bm25_name" => 0.50, "query_type" => "freehand" } } }, "query_response_hit_ids" => %w[prodB prodC] },
          ]
          events = [
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodB" } },
            { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
            { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodB" } },
            { "query_id" => "q3", "action_name" => "view", "event_attributes" => { "product_id" => "prodB" } },
            { "query_id" => "q3", "action_name" => "view", "event_attributes" => { "product_id" => "prodC" } },
          ]
          ubi_data = { queries: queries, events: events }

          dataset = Ltr::DatasetAggregation::DatasetBuilder.call(config_with_additional_qid, ubi_data)

          prod_b_rows = dataset.select { |row| row[:product_id] == "prodB" }
          expect(prod_b_rows.size).to eq(2)

          ingredient_row = prod_b_rows.find { |row| (row[:bm25_name] - 0.60).abs < 1e-6 }
          freehand_row = prod_b_rows.find { |row| (row[:bm25_name] - 0.80).abs < 1e-6 }

          expect(ingredient_row[:view_count]).to eq(3)
          expect(freehand_row[:view_count]).to eq(3)
          expect(ingredient_row[:qid]).not_to eq(freehand_row[:qid])
        end

        it "extracts additional field values from top-level query data" do
          config_with_additional_qid = instance_double(
            Ltr::ConfigLoader,
            seed: 123,
            debug_mode?: false,
            hit_ids_field: "query_response_hit_ids",
            query_id_field: "query_id",
            doc_id_field: "product_id",
            dataset_builder: {
              "split_ratios" => { "train" => 1.0, "val" => 0.0, "test" => 0.0 },
              "should_shuffle_data" => false,
              "min_documents_per_query" => 2,
              "additional_qid_fields" => ["application"],
              "conversion_rate_targets" => [{ "name" => "ctr", "numerator" => "view_count", "weight" => 1.0, "nu" => 1.0 }],
            },
            hyperparameters: {},
            label_transformer: nil,
            feature_engineering: [],
            feature_transformations: {}
          )

          queries = [
            { "query_id" => "q1", "user_query" => "vitamin c", "application" => "customer_app", "timestamp" => base_time, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.90 }, "prodB" => { "bm25_name" => 0.75 } } }, "query_response_hit_ids" => %w[prodA prodB] },
            { "query_id" => "q2", "user_query" => "vitamin c", "application" => "staff_app", "timestamp" => base_time + 1, "query_attributes" => { "scores" => { "prodB" => { "bm25_name" => 0.85 }, "prodC" => { "bm25_name" => 0.65 } } }, "query_response_hit_ids" => %w[prodB prodC] },
          ]
          events = [
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodB" } },
            { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodB" } },
            { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodC" } },
          ]
          ubi_data = { queries: queries, events: events }

          dataset = Ltr::DatasetAggregation::DatasetBuilder.call(config_with_additional_qid, ubi_data)

          prod_b_rows = dataset.select { |row| row[:product_id] == "prodB" }
          expect(prod_b_rows.size).to eq(2)

          customer_app_row = prod_b_rows.find { |row| (row[:bm25_name] - 0.75).abs < 1e-6 }
          staff_app_row = prod_b_rows.find { |row| (row[:bm25_name] - 0.85).abs < 1e-6 }

          expect(customer_app_row[:qid]).not_to eq(staff_app_row[:qid])
        end

        it "defaults to empty additional_qid_fields when not configured" do
          queries = [
            { "query_id" => "q1", "user_query" => "vitamin c", "timestamp" => base_time, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.90, "query_type" => "ingredient" }, "prodB" => { "bm25_name" => 0.70, "query_type" => "ingredient" } } }, "query_response_hit_ids" => %w[prodA prodB] },
            { "query_id" => "q2", "user_query" => "vitamin c", "timestamp" => base_time + 1, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.85, "query_type" => "brand" }, "prodC" => { "bm25_name" => 0.60, "query_type" => "brand" } } }, "query_response_hit_ids" => %w[prodA prodC] },
          ]
          events = [
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodB" } },
            { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
            { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodC" } },
          ]
          ubi_data = { queries: queries, events: events }

          dataset = Ltr::DatasetAggregation::DatasetBuilder.call(config, ubi_data)

          expect(dataset.count).to eq(3)
          expect(dataset.first[:view_count]).to eq(2)
        end
      end

      context "when filtering by min_documents_per_query" do
        it "removes queries with fewer documents than the configured minimum, using the default of 3" do
          config_with_default_min = instance_double(
            Ltr::ConfigLoader,
            seed: 123,
            debug_mode?: false,
            hit_ids_field: "query_response_hit_ids",
            query_id_field: "query_id",
            doc_id_field: "product_id",
            dataset_builder: {
              "split_ratios" => { "train" => 1.0, "val" => 0.0, "test" => 0.0 },
              "should_shuffle_data" => false,
              "conversion_rate_targets" => [{ "name" => "ctr", "numerator" => "view_count", "weight" => 1.0, "nu" => 1.0 }],
            },
            hyperparameters: {},
            label_transformer: nil,
            feature_engineering: [],
            feature_transformations: {}
          )

          queries = [
            { "query_id" => "q1", "user_query" => "query1", "timestamp" => base_time, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.90 }, "prodB" => { "bm25_name" => 0.80 }, "prodC" => { "bm25_name" => 0.70 } } }, "query_response_hit_ids" => %w[prodA prodB prodC] },
            { "query_id" => "q2", "user_query" => "query2", "timestamp" => base_time + 1, "query_attributes" => { "scores" => { "prodD" => { "bm25_name" => 0.85 }, "prodE" => { "bm25_name" => 0.75 } } }, "query_response_hit_ids" => %w[prodD prodE] },
            { "query_id" => "q3", "user_query" => "query3", "timestamp" => base_time + 2, "query_attributes" => { "scores" => { "prodF" => { "bm25_name" => 0.70 } } }, "query_response_hit_ids" => %w[prodF] },
          ]
          events = [
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodB" } },
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodC" } },
            { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodD" } },
            { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodE" } },
            { "query_id" => "q3", "action_name" => "view", "event_attributes" => { "product_id" => "prodF" } },
          ]
          ubi_data = { queries: queries, events: events }

          dataset = Ltr::DatasetAggregation::DatasetBuilder.call(config_with_default_min, ubi_data)

          expect(dataset.count).to eq(3)
          remaining_rows = dataset.select { true }
          expect(remaining_rows.pluck(:user_query).uniq).to eq(["query1"])
        end

        it "honors a configured min_documents_per_query override" do
          config_with_custom_min = instance_double(
            Ltr::ConfigLoader,
            seed: 123,
            debug_mode?: false,
            hit_ids_field: "query_response_hit_ids",
            query_id_field: "query_id",
            doc_id_field: "product_id",
            dataset_builder: {
              "split_ratios" => { "train" => 1.0, "val" => 0.0, "test" => 0.0 },
              "should_shuffle_data" => false,
              "min_documents_per_query" => 2,
              "conversion_rate_targets" => [{ "name" => "ctr", "numerator" => "view_count", "weight" => 1.0, "nu" => 1.0 }],
            },
            hyperparameters: {},
            label_transformer: nil,
            feature_engineering: [],
            feature_transformations: {}
          )

          queries = [
            { "query_id" => "q1", "user_query" => "query1", "timestamp" => base_time, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.90 }, "prodB" => { "bm25_name" => 0.80 } } }, "query_response_hit_ids" => %w[prodA prodB] },
            { "query_id" => "q2", "user_query" => "query2", "timestamp" => base_time + 1, "query_attributes" => { "scores" => { "prodC" => { "bm25_name" => 0.70 } } }, "query_response_hit_ids" => %w[prodC] },
          ]
          events = [
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodB" } },
            { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodC" } },
          ]
          ubi_data = { queries: queries, events: events }

          dataset = Ltr::DatasetAggregation::DatasetBuilder.call(config_with_custom_min, ubi_data)

          expect(dataset.count).to eq(2)
          remaining_rows = dataset.select { true }
          expect(remaining_rows.pluck(:user_query).uniq).to eq(["query1"])
        end
      end

      context "with feature engineering" do
        let(:config_with_engineering) do
          instance_double(
            Ltr::ConfigLoader,
            seed: 123,
            debug_mode?: false,
            hit_ids_field: "query_response_hit_ids",
            query_id_field: "query_id",
            doc_id_field: "product_id",
            dataset_builder: {
              "split_ratios" => { "train" => 1.0, "val" => 0.0, "test" => 0.0 },
              "should_shuffle_data" => false,
              "min_documents_per_query" => 2,
              "conversion_rate_targets" => [{ "name" => "ctr", "numerator" => "view_count", "weight" => 1.0, "nu" => 1.0 }],
            },
            hyperparameters: {},
            label_transformer: nil,
            feature_engineering: %w[rank relative_score],
            feature_transformations: {}
          )
        end

        it "adds rank and relative_score features for BM25 fields" do
          queries = [
            { "query_id" => "q1", "user_query" => "query1", "timestamp" => base_time, "query_attributes" => { "scores" => {
              "prodA" => { "bm25_name" => 0.8, "bm25_brand" => 0.6 },
              "prodB" => { "bm25_name" => 0.2, "bm25_brand" => 0.0 },
            } }, "query_response_hit_ids" => %w[prodA prodB] },
          ]
          events = [
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodB" } },
          ]
          ubi_data = { queries: queries, events: events }

          dataset = Ltr::DatasetAggregation::DatasetBuilder.call(config_with_engineering, ubi_data)

          prod_a_row = dataset.find { |row| row[:product_id] == "prodA" }
          prod_b_row = dataset.find { |row| row[:product_id] == "prodB" }

          expect(prod_a_row[:bm25_name_rank]).to eq(1)
          expect(prod_b_row[:bm25_name_rank]).to eq(2)
          expect(prod_a_row[:bm25_name_relative_score]).to eq(1.0)
          expect(prod_b_row[:bm25_name_relative_score]).to eq(0.25)

          expect(prod_a_row[:bm25_brand_rank]).to eq(1)
          expect(prod_b_row[:bm25_brand_rank]).to eq(-1)
        end

        it "computes features independently per query group" do
          queries = [
            { "query_id" => "q1", "user_query" => "query1", "timestamp" => base_time, "query_attributes" => { "scores" => {
              "prodA" => { "bm25_name" => 0.9 },
              "prodB" => { "bm25_name" => 0.3 },
            } }, "query_response_hit_ids" => %w[prodA prodB] },
            { "query_id" => "q2", "user_query" => "query2", "timestamp" => base_time + 1, "query_attributes" => { "scores" => {
              "prodC" => { "bm25_name" => 0.5 },
              "prodD" => { "bm25_name" => 0.8 },
            } }, "query_response_hit_ids" => %w[prodC prodD] },
          ]
          events = [
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodB" } },
            { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodC" } },
            { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodD" } },
          ]
          ubi_data = { queries: queries, events: events }

          dataset = Ltr::DatasetAggregation::DatasetBuilder.call(config_with_engineering, ubi_data)

          prod_a = dataset.find { |row| row[:product_id] == "prodA" }
          prod_d = dataset.find { |row| row[:product_id] == "prodD" }

          expect(prod_a[:bm25_name_rank]).to eq(1)
          expect(prod_d[:bm25_name_rank]).to eq(1)
        end

        it "does not add engineered features when feature_engineering is empty" do
          queries = [
            { "query_id" => "q1", "user_query" => "query1", "timestamp" => base_time, "query_attributes" => { "scores" => {
              "prodA" => { "bm25_name" => 0.9 },
              "prodB" => { "bm25_name" => 0.3 },
            } }, "query_response_hit_ids" => %w[prodA prodB] },
          ]
          events = [
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodB" } },
          ]
          ubi_data = { queries: queries, events: events }

          dataset = Ltr::DatasetAggregation::DatasetBuilder.call(config, ubi_data)

          prod_a_row = dataset.find { |row| row[:product_id] == "prodA" }
          expect(prod_a_row.keys).not_to include(:bm25_name_rank, :bm25_name_relative_score)
        end
      end

      context "with one-hot encoding of string features" do
        let(:queries) do
          [
            { "query_id" => "q1", "user_query" => "query1", "timestamp" => base_time, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.90, "query_type" => "query" }, "prodD" => { "bm25_name" => 0.50, "query_type" => "query" } } }, "query_response_hit_ids" => %w[prodA prodD] },
            { "query_id" => "q2", "user_query" => "query2", "timestamp" => base_time + 1, "query_attributes" => { "scores" => { "prodB" => { "bm25_name" => 0.85, "query_type" => "ingredient" }, "prodE" => { "bm25_name" => 0.55, "query_type" => "ingredient" } } }, "query_response_hit_ids" => %w[prodB prodE] },
            { "query_id" => "q3", "user_query" => "query3", "timestamp" => base_time + 2, "query_attributes" => { "scores" => { "prodC" => { "bm25_name" => 0.80, "query_type" => "brand" }, "prodF" => { "bm25_name" => 0.45, "query_type" => "brand" } } }, "query_response_hit_ids" => %w[prodC prodF] },
          ]
        end

        let(:ubi_data) { { queries: queries, events: events } }

        let(:events) do
          [
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
            { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodB" } },
            { "query_id" => "q3", "action_name" => "view", "event_attributes" => { "product_id" => "prodC" } },
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodD" } },
            { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodE" } },
            { "query_id" => "q3", "action_name" => "view", "event_attributes" => { "product_id" => "prodF" } },
          ]
        end

        it "one-hot encodes string features" do
          dataset = Ltr::DatasetAggregation::DatasetBuilder.call(config, ubi_data)

          expect(dataset.first.keys).not_to include(:query_type)

          expect(dataset.first.keys).to include(:query_type_query, :query_type_ingredient, :query_type_brand)

          query_row = dataset.find { |row| row[:product_id] == "prodA" }
          expect(query_row[:query_type_query]).to eq(1)
          expect(query_row[:query_type_ingredient]).to eq(0)
          expect(query_row[:query_type_brand]).to eq(0)

          ingredient_row = dataset.find { |row| row[:product_id] == "prodB" }
          expect(ingredient_row[:query_type_query]).to eq(0)
          expect(ingredient_row[:query_type_ingredient]).to eq(1)
          expect(ingredient_row[:query_type_brand]).to eq(0)

          brand_row = dataset.find { |row| row[:product_id] == "prodC" }
          expect(brand_row[:query_type_query]).to eq(0)
          expect(brand_row[:query_type_ingredient]).to eq(0)
          expect(brand_row[:query_type_brand]).to eq(1)
        end

        it "exposes the names of the columns it made" do
          builder = Ltr::DatasetAggregation::DatasetBuilder.new(config, ubi_data)
          builder.call

          expect(builder.one_hot_columns).to contain_exactly("query_type_query", "query_type_ingredient", "query_type_brand")
        end

        it "does not encode identifier fields like user_query and product_id" do
          queries = [
            { "query_id" => "q1", "user_query" => "query1", "timestamp" => base_time, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.90 }, "prodC" => { "bm25_name" => 0.70 } } }, "query_response_hit_ids" => %w[prodA prodC] },
            { "query_id" => "q2", "user_query" => "query2", "timestamp" => base_time + 1, "query_attributes" => { "scores" => { "prodB" => { "bm25_name" => 0.85 }, "prodD" => { "bm25_name" => 0.65 } } }, "query_response_hit_ids" => %w[prodB prodD] },
          ]
          events = [
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodC" } },
            { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodB" } },
            { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "prodD" } },
          ]
          ubi_data = { queries: queries, events: events }

          dataset = Ltr::DatasetAggregation::DatasetBuilder.call(config, ubi_data)

          expect(dataset.first[:user_query]).to eq("query1")
          expect(dataset.first[:product_id]).to eq("prodA")

          expect(dataset.first.keys).not_to include(:user_query_query2, :product_id_prodB)
        end
      end

      context "with feature transformations" do
        it "applies log1p to configured count features after doc popularity scores" do
          config_with_transforms = instance_double(
            Ltr::ConfigLoader,
            seed: 123,
            debug_mode?: false,
            hit_ids_field: "query_response_hit_ids",
            query_id_field: "query_id",
            doc_id_field: "product_id",
            dataset_builder: {
              "split_ratios" => { "train" => 1.0, "val" => 0.0, "test" => 0.0 },
              "should_shuffle_data" => false,
              "min_documents_per_query" => 2,
              "conversion_rate_targets" => default_rate_targets,
            },
            hyperparameters: {},
            label_transformer: nil,
            feature_engineering: [],
            feature_transformations: { "log1p" => %w[view_count purchase_count] },
            all_features: %w[bm25_name view_count purchase_count]
          )

          queries = [
            { "query_id" => "q1", "user_query" => "query1", "timestamp" => base_time, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.90 }, "prodB" => { "bm25_name" => 0.80 } } }, "query_response_hit_ids" => %w[prodA prodB] },
          ]
          events = [
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
            { "query_id" => "q1", "action_name" => "purchase", "event_attributes" => { "product_id" => "prodA" } },
            { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodB" } },
          ]
          ubi_data = { queries: queries, events: events }

          dataset = Ltr::DatasetAggregation::DatasetBuilder.call(config_with_transforms, ubi_data)

          prod_a_row = dataset.find { |row| row[:product_id] == "prodA" }
          prod_b_row = dataset.find { |row| row[:product_id] == "prodB" }

          expect(prod_a_row[:view_count]).to be_within(0.001).of(Math.log(2))
          expect(prod_a_row[:purchase_count]).to be_within(0.001).of(Math.log(2))
          expect(prod_b_row[:view_count]).to be_within(0.001).of(Math.log(2))

          expect(prod_a_row[:bm25_name]).to eq(0.90)
        end
      end

      it "keeps at most ceil(ratio x positives) label-0 negatives per query with cascade_cutoff off" do
        config_with_negatives = instance_double(
          Ltr::ConfigLoader,
          seed: 123,
          debug_mode?: false,
          hit_ids_field: "query_response_hit_ids",
          query_id_field: "query_id",
          doc_id_field: "product_id",
          dataset_builder: config.dataset_builder.merge("cascade_cutoff" => false, "negative_downsample_ratio" => 0.5),
          hyperparameters: {},
          label_transformer: nil,
          feature_engineering: [],
          feature_transformations: {}
        )
        hit_ids = %w[prodA prodB prodC prodD prodE]
        queries = [
          { "query_id" => "q1", "user_query" => "query1", "timestamp" => base_time, "query_attributes" => { "scores" => hit_ids.to_h { |doc_id| [doc_id, { "bm25_name" => 0.5 }] } }, "query_response_hit_ids" => hit_ids },
        ]
        events = [
          { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "prodA" } },
        ]

        dataset = Ltr::DatasetAggregation::DatasetBuilder.call(config_with_negatives, { queries: queries, events: events })

        expect(dataset.select { |row| row[:label].zero? }.map { |row| row[:product_id] }).to contain_exactly(satisfy { |id| %w[prodB prodC prodD prodE].include?(id) })
        expect(dataset.find { |row| row[:product_id] == "prodA" }[:label]).to be > 0
      end
    end

    context "with invalid inputs" do
      it "raises when ubi_data is not a hash" do
        expect do
          Ltr::DatasetAggregation::DatasetBuilder.call(config, "not a hash")
        end.to raise_error(ArgumentError, /UBI data must be a hash/)
      end

      it "raises when missing :queries key" do
        expect do
          Ltr::DatasetAggregation::DatasetBuilder.call(config, { events: [] })
        end.to raise_error(ArgumentError, /UBI data must contain :queries key/)
      end

      it "raises when missing :events key" do
        expect do
          Ltr::DatasetAggregation::DatasetBuilder.call(config, { queries: [] })
        end.to raise_error(ArgumentError, /UBI data must contain :events key/)
      end

      it "raises the no-rows error when queries is empty" do
        expect do
          Ltr::DatasetAggregation::DatasetBuilder.call(config, { queries: [], events: [{}] })
        end.to raise_error(Ltr::InvalidDatasetError, /Aggregation produced no rows/)
      end

      it "raises the no-rows error when events is empty" do
        expect do
          Ltr::DatasetAggregation::DatasetBuilder.call(config, { queries: [{}], events: [] })
        end.to raise_error(Ltr::InvalidDatasetError, /Aggregation produced no rows/)
      end

      it "raises when query_id_field is not a string" do
        expect do
          Ltr::DatasetAggregation::DatasetBuilder.call(
            config,
            { queries: [{ "id" => "q" }], events: [{ "id" => "q" }] },
            query_id_field: 123
          )
        end.to raise_error(ArgumentError, /Query ID field must be a string/)
      end
    end

    context "with request feature engineering" do
      before { allow(config).to receive(:feature_engineering).and_return(%w[rank relative_score]) }

      it "keeps full-request values after negative downsampling" do
        settings = config.dataset_builder.merge("cascade_cutoff" => false, "negative_downsample_ratio" => 0.5)
        allow(config).to receive(:dataset_builder).and_return(settings)
        queries = [
          { "query_id" => "q1", "user_query" => "shoes", "timestamp" => base_time, "query_attributes" => { "scores" => {
            "P1" => { "bm25_name" => 4 }, "P2" => { "bm25_name" => 2 },
            "neg-a" => { "bm25_name" => 1 }, "neg-b" => { "bm25_name" => 10 }
          } }, "query_response_hit_ids" => %w[P1 P2 neg-a neg-b] },
        ]
        events = [{ "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "P2" } }]

        dataset = described_class.call(config, { queries: queries, events: events })
        values = dataset[:product_id].to_a.zip(dataset[:bm25_name_rank].to_a, dataset[:bm25_name_relative_score].to_a).sort

        expect(values).to eq([["P1", 2, 0.4], ["P2", 3, 0.2], ["neg-a", 4, 0.1]])
      end

      it "keeps request values in distinct query_type groups" do
        settings = config.dataset_builder.merge("additional_qid_fields" => ["query_type"])
        allow(config).to receive(:dataset_builder).and_return(settings)
        queries = [
          { "query_id" => "q1", "user_query" => "shoes", "timestamp" => base_time, "query_type" => "brand", "query_attributes" => { "scores" => {
            "P1" => { "bm25_name" => 4 }, "P2" => { "bm25_name" => 10 }
          } }, "query_response_hit_ids" => %w[P1 P2] },
          { "query_id" => "q2", "user_query" => "shoes", "timestamp" => base_time + 1, "query_type" => "category", "query_attributes" => { "scores" => {
            "P1" => { "bm25_name" => 8 }, "P2" => { "bm25_name" => 2 }
          } }, "query_response_hit_ids" => %w[P1 P2] },
        ]
        events = [
          { "query_id" => "q1", "action_name" => "view", "event_attributes" => { "product_id" => "P2" } },
          { "query_id" => "q2", "action_name" => "view", "event_attributes" => { "product_id" => "P2" } },
        ]

        dataset = described_class.call(config, { queries: queries, events: events })
        values = dataset[:qid].to_a.zip(dataset[:product_id].to_a, dataset[:bm25_name_rank].to_a, dataset[:bm25_name_relative_score].to_a).sort

        expect(values).to eq([[1, "P1", 2, 0.4], [1, "P2", 1, 1.0], [2, "P1", 1, 1.0], [2, "P2", 2, 0.25]])
      end
    end
  end

  describe "Context.build field names" do
    let(:context_class) { Ltr::DatasetAggregation::DatasetBuilder::Context }
    let(:custom_config) do
      instance_double(
        Ltr::ConfigLoader,
        seed: 123,
        debug_mode?: false,
        hit_ids_field: "query_response_hit_ids",
        query_id_field: "session_id",
        doc_id_field: "item_id",
        dataset_builder: {}
      )
    end

    it "reads the query and doc id fields from the config" do
      context = context_class.build(custom_config)

      expect(context.query_id_field).to eq("session_id")
      expect(context.doc_id_field).to eq("item_id")
    end

    it "prefers explicit arguments over the config" do
      context = context_class.build(custom_config, query_id_field: "argument_query", doc_id_field: "argument_doc")

      expect(context.query_id_field).to eq("argument_query")
      expect(context.doc_id_field).to eq("argument_doc")
    end
  end

  describe "split ratios on the context" do
    let(:context_class) { Ltr::DatasetAggregation::DatasetBuilder::Context }

    def config_with_dataset_builder(dataset_builder)
      instance_double(
        Ltr::ConfigLoader,
        seed: 123,
        hit_ids_field: "query_response_hit_ids",
        query_id_field: "query_id",
        doc_id_field: "item_id",
        dataset_builder: dataset_builder,
        debug_mode?: false
      )
    end

    it "uses the default ratios when split_ratios is not set" do
      context = context_class.build(config_with_dataset_builder({}))

      expect(context.split_ratios).to eq("train" => 0.7, "val" => 0.15, "test" => 0.15)
    end

    it "ignores the removed test_split_ratio key" do
      context = context_class.build(config_with_dataset_builder("test_split_ratio" => 0.5))

      expect(context.split_ratios).to eq("train" => 0.7, "val" => 0.15, "test" => 0.15)
    end
  end

  describe "debug_mode on the context" do
    let(:context_class) { Ltr::DatasetAggregation::DatasetBuilder::Context }

    def config_with_debug_mode(configured)
      instance_double(
        Ltr::ConfigLoader,
        seed: 123,
        hit_ids_field: "query_response_hit_ids",
        query_id_field: "session_id",
        doc_id_field: "item_id",
        dataset_builder: {},
        debug_mode?: configured
      )
    end

    it "is true when the argument is true and the config is unset" do
      context = context_class.build(config_with_debug_mode(false), debug_mode: true)

      expect(context.debug_mode).to be(true)
    end

    it "is false when the argument is false and the config is true" do
      context = context_class.build(config_with_debug_mode(true), debug_mode: false)

      expect(context.debug_mode).to be(false)
    end

    it "uses the config value when no argument is given" do
      expect(context_class.build(config_with_debug_mode(true)).debug_mode).to be(true)
      expect(context_class.build(config_with_debug_mode(false)).debug_mode).to be(false)
    end

    it "gives the finalizer the builder's debug_mode argument over the config" do
      ubi_data = {
        queries: [{ "query_id" => "q1", "user_query" => "query one", "timestamp" => base_time, "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.90 } } }, "query_response_hit_ids" => %w[prodA] }],
        events: [{ "query_id" => "q1", "action_name" => "purchase", "event_attributes" => { "product_id" => "prodA" } }],
      }
      expect(Ltr::DatasetAggregation::DatasetFinalizer).to receive(:call).with(anything, anything, debug_mode: true)

      described_class.call(config, ubi_data, debug_mode: true)
    end
  end
end
