# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Inference::LocalReranker do
  let(:items) do
    [
      {
        "id" => "item_1",
        "fields" => [
          { "name" => "feature_1", "value" => 1.5 },
          { "name" => "feature_2", "value" => 2.0 },
        ],
      },
      {
        "id" => "item_2",
        "fields" => [
          { "name" => "feature_1", "value" => 0.8 },
          { "name" => "feature_2", "value" => 1.2 },
        ],
      },
    ]
  end

  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      local_deploy_enabled?: true,
      local_deploy_path: "/path/to/model.json"
    )
  end

  let(:mock_model) do
    instance_double(XGBoost::Booster, predict: [0.8, 0.3], feature_names: %w[feature_1 feature_2], attr: nil)
  end

  let(:mock_dmatrix) do
    instance_double(XGBoost::DMatrix)
  end

  before do
    allow(XGBoost::DMatrix).to receive(:new).and_return(mock_dmatrix)
    allow(XGBoost::Booster).to receive(:new).and_return(mock_model)
    Ltr::Inference::LocalReranker.reset!
  end

  describe "#call" do
    context "when a field value is nil" do
      it "sends nil to the model as a missing value, as inference.py does" do
        items[0]["fields"][1]["value"] = nil

        Ltr::Inference::LocalReranker.call(items, config)

        expect(XGBoost::DMatrix).to have_received(:new).with([[1.5, nil], [0.8, 1.2]])
      end
    end

    context "when an item has no fields" do
      it "scores an item with no fields key and an item with null fields as missing values, as inference.py does" do
        items << { "id" => "item_3" } << { "id" => "item_4", "fields" => nil }

        result = Ltr::Inference::LocalReranker.call(items, config)

        expect(XGBoost::DMatrix).to have_received(:new).with([[1.5, 2.0], [0.8, 1.2], [nil, nil], [nil, nil]])
        expect(result["items"].size).to eq(4)
      end
    end

    context "when the model reads engineered features and an item has no fields" do
      it "gives that item NaN for the rank and relative score, as inference.py does" do
        engineered = instance_double(XGBoost::Booster, predict: [0.0] * 4, feature_names: %w[bm25_name bm25_name_rank bm25_name_relative_score], attr: nil)
        allow(XGBoost::Booster).to receive(:new).and_return(engineered)
        scored = [
          { "id" => "item_1", "fields" => [{ "name" => "bm25_name", "value" => 2.0 }] },
          { "id" => "item_2", "fields" => [{ "name" => "bm25_name", "value" => 1.0 }] },
        ]

        Ltr::Inference::LocalReranker.call([{ "id" => "item_3" }, { "id" => "item_4", "fields" => nil }] + scored, config)

        expect(XGBoost::DMatrix).to have_received(:new).with([[nil, nil, nil], [nil, nil, nil], [2.0, 1.0, 1.0], [1.0, 2.0, 0.5]])
      end
    end

    context "when a value is NaN" do
      it "reads a NaN plain feature as nil, like nil" do
        items[0]["fields"][1]["value"] = Float::NAN

        Ltr::Inference::LocalReranker.call(items, config)

        expect(XGBoost::DMatrix).to have_received(:new).with([[1.5, nil], [0.8, 1.2]])
      end

      it "takes the feature store value for a NaN, like nil" do
        allow(mock_model).to receive(:attr) { |key| (key == :feature_store) ? JSON.generate("feature_2" => { "item_1" => 7.0 }) : nil }
        items[0]["fields"][1]["value"] = Float::NAN

        Ltr::Inference::LocalReranker.call(items, config)

        expect(XGBoost::DMatrix).to have_received(:new).with([[1.5, 7.0], [0.8, 1.2]])
      end

      it "gives a one-hot column the transformed 0 for a NaN, like nil" do
        steps = [{ "feature" => "feature_2", "transform" => "z_score", "mean" => 0.5, "std" => 0.5 }]
        allow(mock_model).to receive(:attr) do |key|
          { feature_transforms: JSON.generate(steps), one_hot_columns: JSON.generate(["feature_2"]) }[key]
        end
        items[0]["fields"][1]["value"] = Float::NAN

        Ltr::Inference::LocalReranker.call(items, config)

        expect(XGBoost::DMatrix).to have_received(:new).with([[1.5, -1.0], [0.8, 1.4]])
      end
    end

    context "when a computed relative score overflows the float32 range" do
      it "clamps it, as inference.py does" do
        allow(mock_model).to receive_messages(feature_names: %w[bm25_name bm25_name_relative_score], predict: [0.9, 0.2])
        scored = [
          { "id" => "item_1", "fields" => [{ "name" => "bm25_name", "value" => -3e38 }] },
          { "id" => "item_2", "fields" => [{ "name" => "bm25_name", "value" => 1e-30 }] },
        ]

        Ltr::Inference::LocalReranker.call(scored, config)

        expect(XGBoost::DMatrix).to have_received(:new).with([[-3e38, -Ltr::Features::Float32Range::FLOAT32_MAX], [1e-30, 1.0]])
      end
    end

    context "when a value is infinite or past the float32 range" do
      let(:max) { Ltr::Features::Float32Range::FLOAT32_MAX }

      [
        ["Infinity", Float::INFINITY, :max],
        ["-Infinity", -Float::INFINITY, :min],
        ["1e39", 1e39, :max],
        ["-1e39", -1e39, :min],
        ["the text 1e999", "1e999", :max],
        ["a huge integer", 10**400, :max],
      ].each do |label, value, side|
        it "clamps #{label} to the float32 limit and still scores the item" do
          items[0]["fields"][1]["value"] = value
          limit = (side == :max) ? max : -max

          result = Ltr::Inference::LocalReranker.call(items, config)

          expect(XGBoost::DMatrix).to have_received(:new).with([[1.5, limit], [0.8, 1.2]])
          expect(result["items"].size).to eq(2)
        end
      end

      it "clamps an infinite ranked score before the rank and relative score, as inference.py does" do
        allow(mock_model).to receive_messages(feature_names: %w[bm25_name bm25_name_rank bm25_name_relative_score], predict: [0.9, 0.2])
        scored = [
          { "id" => "item_1", "fields" => [{ "name" => "bm25_name", "value" => Float::INFINITY }] },
          { "id" => "item_2", "fields" => [{ "name" => "bm25_name", "value" => 1.0 }] },
        ]

        Ltr::Inference::LocalReranker.call(scored, config)

        expect(XGBoost::DMatrix).to have_received(:new).with([[max, 1, 1.0], [1.0, 2, 0.0]])
      end

      it "clamps a z_score that passes the float32 range" do
        steps = [{ "feature" => "feature_2", "transform" => "z_score", "mean" => 0.0, "std" => 0.5 }]
        allow(mock_model).to receive(:attr) { |key| (key == :feature_transforms) ? JSON.generate(steps) : nil }
        items[0]["fields"][1]["value"] = 3e38

        Ltr::Inference::LocalReranker.call(items, config)

        expect(XGBoost::DMatrix).to have_received(:new).with([[1.5, max], [0.8, 2.4]])
      end

      it "still raises for a text that is not a number" do
        items[0]["fields"][1]["value"] = "abc"

        expect { Ltr::Inference::LocalReranker.call(items, config) }.to raise_error(ArgumentError)
      end
    end

    context "when a value is a boolean" do
      it "leaves true and false in the caller's fields" do
        items[0]["fields"][1]["value"] = true
        items[1]["fields"][1]["value"] = false

        Ltr::Inference::LocalReranker.call(items, config)

        expect(items.map { |item| item["fields"][1]["value"] }).to eq([true, false])
      end
    end

    context "when model is loaded on first access" do
      it "loads model when first accessed and returns ranked results" do
        result = Ltr::Inference::LocalReranker.call(items, config)

        expect(XGBoost::Booster).to have_received(:new).with(model_file: "/path/to/model.json")
        expect(mock_model).to have_received(:predict).with(mock_dmatrix)
        expect(result["items"]).to eq([
          { "item" => "item_1", "score" => 0.8 },
          { "item" => "item_2", "score" => 0.3 },
        ])
        expect(result["took_seconds"]).to be_a(Float)
      end
    end

    context "when model is reused across multiple instances" do
      it "loads model once and reuses for all instances" do
        result1 = Ltr::Inference::LocalReranker.call(items, config)
        result2 = Ltr::Inference::LocalReranker.call(items, config)

        expect(XGBoost::Booster).to have_received(:new).once.with(model_file: "/path/to/model.json")
        expect(mock_model).to have_received(:predict).twice.with(mock_dmatrix)
        expect(result1["items"]).to eq([
          { "item" => "item_1", "score" => 0.8 },
          { "item" => "item_2", "score" => 0.3 },
        ])
        expect(result2["took_seconds"]).to be_a(Float)
      end
    end

    context "when custom model path is provided" do
      it "uses the custom model path" do
        custom_path = "/custom/path/to/model.json"

        Ltr::Inference::LocalReranker.call(items, config, custom_path)

        expect(XGBoost::Booster).to have_received(:new).with(model_file: custom_path)
      end
    end

    context "when different model paths are used" do
      let(:alternate_config) do
        instance_double(
          Ltr::ConfigLoader,
          local_deploy_enabled?: true,
          local_deploy_path: "/alternate/path/to/model.json"
        )
      end

      it "loads and caches each model separately" do
        Ltr::Inference::LocalReranker.call(items, config)
        Ltr::Inference::LocalReranker.call(items, alternate_config)

        expect(XGBoost::Booster).to have_received(:new).with(model_file: "/path/to/model.json")
        expect(XGBoost::Booster).to have_received(:new).with(model_file: "/alternate/path/to/model.json")
      end
    end

    context "when items have symbol keys" do
      let(:symbol_items) do
        [
          {
            id: "item_1",
            fields: [
              { name: "feature_1", value: 1.5 },
            ],
          },
        ]
      end

      it "converts keys to strings and processes successfully" do
        result = Ltr::Inference::LocalReranker.call(symbol_items, config)

        expect(result["items"]).to eq([
          { "item" => "item_1", "score" => 0.8 },
        ])
      end
    end

    context "when items have missing features" do
      let(:items_with_missing_features) do
        [
          {
            "id" => "item_1",
            "fields" => [
              { "name" => "feature_1", "value" => 1.5 },
            ],
          },
        ]
      end

      it "handles missing features as nil values" do
        allow(mock_model).to receive(:predict).and_return([0.5])

        result = Ltr::Inference::LocalReranker.call(items_with_missing_features, config)

        expect(XGBoost::DMatrix).to have_received(:new).with([[1.5, nil]])
        expect(result["items"]).to eq([
          { "item" => "item_1", "score" => 0.5 },
        ])
      end
    end

    context "when predictions result in different scores" do
      it "sorts items by score in descending order" do
        allow(mock_model).to receive(:predict).and_return([0.3, 0.8])

        result = Ltr::Inference::LocalReranker.call(items, config)

        expect(result["items"]).to eq([
          { "item" => "item_2", "score" => 0.8 },
          { "item" => "item_1", "score" => 0.3 },
        ])
      end
    end

    context "when feature engineering is configured" do
      let(:bm25_items) do
        [
          {
            "id" => "item_1",
            "fields" => [
              { "name" => "bm25_name", "value" => 0.9 },
              { "name" => "bm25_brand", "value" => 0.6 },
            ],
          },
          {
            "id" => "item_2",
            "fields" => [
              { "name" => "bm25_name", "value" => 0.3 },
              { "name" => "bm25_brand", "value" => 0.0 },
            ],
          },
        ]
      end

      let(:bm25_config) do
        instance_double(
          Ltr::ConfigLoader,
          local_deploy_enabled?: true,
          local_deploy_path: "/path/to/model.json"
        )
      end

      it "applies feature engineering before building feature matrix" do
        allow(mock_model).to receive_messages(feature_names: %w[bm25_name bm25_brand bm25_name_rank bm25_brand_rank], predict: [0.9, 0.2])

        result = Ltr::Inference::LocalReranker.call(bm25_items, bm25_config)

        expect(XGBoost::DMatrix).to have_received(:new).with(
          [[0.9, 0.6, 1, 1], [0.3, 0.0, 2, -1]]
        )
        expect(result["items"]).to eq([
          { "item" => "item_1", "score" => 0.9 },
          { "item" => "item_2", "score" => 0.2 },
        ])
      end
    end

    context "when the model has no feature names" do
      it "raises ConfigurationError telling the user to train it again" do
        allow(mock_model).to receive(:feature_names).and_return(nil)

        expect {
          Ltr::Inference::LocalReranker.call(items, config)
        }.to raise_error(Ltr::ConfigurationError, "/path/to/model.json has no feature names. Train it again.")
      end
    end

    context "when fields have symbol keys and the model needs a rank feature" do
      it "computes the rank and leaves string-keyed fields in the caller's arrays" do
        allow(mock_model).to receive_messages(feature_names: %w[bm25_name bm25_name_rank], predict: [0.9, 0.2])
        symbol_items = [
          { id: "item_1", fields: [{ name: "bm25_name", value: 0.9 }] },
          { id: "item_2", fields: [{ name: "bm25_name", value: 0.3 }] },
        ]

        Ltr::Inference::LocalReranker.call(symbol_items, config)

        expect(XGBoost::DMatrix).to have_received(:new).with([[0.9, 1], [0.3, 2]])
        expect(symbol_items.first[:fields]).to eq([
          { "name" => "bm25_name", "value" => 0.9 },
          { "name" => "bm25_name_rank", "value" => 1 },
        ])
      end
    end

    context "when the booster's feature names are in a different order than the request" do
      it "builds the feature row from the booster's names" do
        allow(mock_model).to receive(:feature_names).and_return(%w[feature_2 feature_1])

        Ltr::Inference::LocalReranker.call(items, config)

        expect(XGBoost::DMatrix).to have_received(:new).with([[2.0, 1.5], [1.2, 0.8]])
      end
    end
  end

  describe "items validation" do
    context "when items is not an array" do
      it "raises ArgumentError" do
        expect {
          Ltr::Inference::LocalReranker.call("not_an_array", config)
        }.to raise_error(ArgumentError, "Items must be an Array")
      end
    end

    context "when items array is empty" do
      it "returns empty items with a Float took_seconds" do
        result = Ltr::Inference::LocalReranker.call([], config)

        expect(result).to include("items" => [])
        expect(result["took_seconds"]).to be_a(Float)
      end
    end
  end

  describe "local deploy validation" do
    let(:disabled_config) do
      instance_double(
        Ltr::ConfigLoader,
        local_deploy_enabled?: false,
        local_deploy_path: "/path/to/model.json"
      )
    end

    let(:pathless_config) do
      instance_double(
        Ltr::ConfigLoader,
        local_deploy_enabled?: true,
        local_deploy_path: ""
      )
    end

    it "raises ConfigurationError when deploy.local is off and no custom path is given" do
      expect {
        Ltr::Inference::LocalReranker.call(items, disabled_config)
      }.to raise_error(Ltr::ConfigurationError, /Local inference requires deploy\.local=true/)
      expect(XGBoost::Booster).not_to have_received(:new)
    end

    it "raises ConfigurationError when deploy.local_path is blank and no custom path is given" do
      expect {
        Ltr::Inference::LocalReranker.call(items, pathless_config)
      }.to raise_error(Ltr::ConfigurationError, /Local inference requires deploy\.local=true/)
    end

    it "loads a custom model path even when deploy.local is off" do
      Ltr::Inference::LocalReranker.call(items, disabled_config, "/custom/model.json")

      expect(XGBoost::Booster).to have_received(:new).with(model_file: "/custom/model.json")
    end
  end

  describe "feature extraction" do
    context "when items have fields with symbol keys" do
      let(:symbol_field_items) do
        [
          {
            "id" => "item_1",
            "fields" => [
              { name: "feature_1", value: 1.5 },
            ],
          },
        ]
      end

      it "converts field keys to strings and extracts features" do
        Ltr::Inference::LocalReranker.call(symbol_field_items, config)

        expect(XGBoost::DMatrix).to have_received(:new).with([[1.5, nil]])
      end
    end
  end

  describe "the shared serving rows fixture" do
    serving_rows = JSON.parse(File.read(File.expand_path("../../fixtures/serving_rows.json", __dir__)))

    serving_rows["cases"].each do |example_case|
      context "with the case: #{example_case["name"]}" do
        let(:case_config) do
          instance_double(
            Ltr::ConfigLoader,
            local_deploy_enabled?: true,
            local_deploy_path: "/path/to/model.json"
          )
        end
        let(:model_attributes) do
          attributes = { feature_transforms: JSON.generate(example_case.fetch("steps", serving_rows["steps"])) }
          attributes[:one_hot_columns] = JSON.generate(example_case["one_hot_columns"]) if example_case["one_hot_columns"]
          attributes[:feature_store] = JSON.generate(example_case["feature_store"]) if example_case["feature_store"]
          attributes
        end

        before do
          allow(mock_model).to receive_messages(feature_names: example_case["booster_feature_names"] || example_case["features"])
          allow(mock_model).to receive(:attr) { |key| model_attributes[key] }
          allow(mock_model).to receive(:predict).and_return(example_case["scores"]) if example_case["scores"]
        end

        if example_case["error"]
          it "raises" do
            expect {
              Ltr::Inference::LocalReranker.call(Marshal.load(Marshal.dump(example_case["items"])), case_config)
            }.to raise_error(ArgumentError, /#{Regexp.escape(example_case["error"])}/)
          end
        else
          it "builds the expected rows and order" do
            result = Ltr::Inference::LocalReranker.call(Marshal.load(Marshal.dump(example_case["items"])), case_config)

            if example_case["expected_rows"].empty?
              expect(XGBoost::DMatrix).not_to have_received(:new)
            else
              expect(XGBoost::DMatrix).to have_received(:new).with(example_case["expected_rows"])
            end
            expect(result["items"].pluck("item")).to eq(example_case["expected_order"]) if example_case["expected_order"]
          end
        end
      end
    end
  end

  describe "one-hot columns" do
    let(:z_score_steps) { [{ "feature" => "brand_acme", "transform" => "z_score", "mean" => 0.5, "std" => 0.5 }] }
    let(:model_attributes) { { feature_transforms: JSON.generate(z_score_steps), one_hot_columns: JSON.generate(["brand_acme"]) } }
    let(:feature_names) { ["brand_acme", "view_count"] }
    let(:one_hot_config) do
      instance_double(
        Ltr::ConfigLoader,
        local_deploy_enabled?: true,
        local_deploy_path: "/path/to/model.json"
      )
    end

    def serve(fields)
      Ltr::Inference::LocalReranker.call([{ "id" => "item_1", "fields" => fields }], one_hot_config)
    end

    before do
      allow(mock_model).to receive_messages(feature_names: feature_names)
      allow(mock_model).to receive(:attr) { |key| model_attributes[key] }
    end

    it "reads the names once per loaded model and keeps them until reset!" do
      2.times { serve([{ "name" => "view_count", "value" => 3 }]) }

      model_attributes[:one_hot_columns] = "[]"
      serve([{ "name" => "view_count", "value" => 3 }])
      expect(XGBoost::DMatrix).to have_received(:new).with([[-1.0, 3.0]]).exactly(3).times

      Ltr::Inference::LocalReranker.reset!
      serve([{ "name" => "view_count", "value" => 3 }])
      expect(XGBoost::DMatrix).to have_received(:new).with([[nil, 3.0]])
    end
  end

  describe "scoring an infinite value with a real booster" do
    let(:real_config) { instance_double(Ltr::ConfigLoader) }
    let(:trained_booster) do
      rows = ([[1.0]] * 4) + ([[Ltr::Features::Float32Range::FLOAT32_MAX]] * 4)
      XGBoost.train(
        { objective: "reg:squarederror", max_depth: 1, eta: 1.0, min_child_weight: 0, seed: 1967 },
        XGBoost::DMatrix.new(Rover::DataFrame.new("view_count" => rows.flatten), label: ([0.0] * 4) + ([1.0] * 4)),
        num_boost_round: 1
      )
    end

    before do
      allow(XGBoost::Booster).to receive(:new).and_call_original
      allow(XGBoost::DMatrix).to receive(:new).and_call_original
    end

    it "scores infinity like the float32 maximum instead of raising" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "model.json")
        trained_booster.save_model(path)
        score = lambda do |value|
          Ltr::Inference::LocalReranker.call([{ "id" => "a", "fields" => [{ "name" => "view_count", "value" => value }] }], real_config, path)["items"].first["score"]
        end

        expect(score.call(Float::INFINITY)).to eq(score.call(Ltr::Features::Float32Range::FLOAT32_MAX))
        expect(score.call(Float::INFINITY)).to be > score.call(1.0)
      end
    end
  end

  describe "scoring a one-hot flag with a real booster" do
    let(:feature_names) { ["brand_acme", "view_count"] }
    let(:real_config) do
      instance_double(Ltr::ConfigLoader)
    end
    let(:z_score_steps) { [{ "feature" => "brand_acme", "transform" => "z_score", "mean" => 3.0, "std" => 1.0 }] }
    let(:trained_booster) do
      rows = ([[-3.0, 1.0]] * 4) + ([[-2.0, 1.0]] * 4) + ([[Float::NAN, 1.0]] * 4)
      labels = ([0.0] * 4) + ([1.0] * 4) + ([1.0] * 4)
      XGBoost.train(
        { objective: "reg:squarederror", max_depth: 1, eta: 1.0, min_child_weight: 0, seed: 1967 },
        XGBoost::DMatrix.new(Rover::DataFrame.new(feature_names.zip(rows.transpose).to_h), label: labels),
        num_boost_round: 1
      )
    end

    around do |example|
      Dir.mktmpdir do |dir|
        @model_dir = dir
        example.run
      end
    end

    before do
      allow(XGBoost::Booster).to receive(:new).and_call_original
      allow(XGBoost::DMatrix).to receive(:new).and_call_original
    end

    def save_model(name, one_hot_columns:)
      Ltr::Features::TransformStore.write_model_steps(trained_booster, z_score_steps)
      Ltr::Features::TransformStore.write_model_one_hot_columns(trained_booster, one_hot_columns)
      File.join(@model_dir, name).tap { |path| trained_booster.save_model(path) }
    end

    def score(path, fields)
      Ltr::Inference::LocalReranker.call([{ "id" => "item_1", "fields" => fields }], real_config, path)["items"].first["score"]
    end

    it "scores an omitted flag like an explicit 0 and unlike a missing value" do
      with_names = save_model("with_names.json", one_hot_columns: ["brand_acme"])
      without_names = save_model("without_names.json", one_hot_columns: [])
      view_count = { "name" => "view_count", "value" => 1 }

      omitted = score(with_names, [view_count])
      explicit_zero = score(with_names, [{ "name" => "brand_acme", "value" => 0 }, view_count])
      sent_one = score(with_names, [{ "name" => "brand_acme", "value" => 1 }, view_count])
      missing = score(without_names, [view_count])

      expect(omitted).to eq(explicit_zero)
      expect(omitted).to be < sent_one
      expect(missing).to eq(sent_one)
    end
  end

  describe "model loading behavior" do
    context "when the model file is overwritten after it was cached" do
      it "keeps the cached model until reset! is called" do
        Dir.mktmpdir do |dir|
          path = File.join(dir, "model.json")
          File.write(path, "old model")
          Ltr::Inference::LocalReranker.call(items, config, path)

          File.write("#{path}.tmp", "new model")
          File.rename("#{path}.tmp", path)
          Ltr::Inference::LocalReranker.call(items, config, path)
          expect(XGBoost::Booster).to have_received(:new).once.with(model_file: path)

          Ltr::Inference::LocalReranker.reset!
          Ltr::Inference::LocalReranker.call(items, config, path)
          expect(XGBoost::Booster).to have_received(:new).twice.with(model_file: path)
        end
      end
    end

    context "when the cached model is replaced during one call" do
      it "uses the same model for the feature names and the prediction" do
        newer_model = instance_double(XGBoost::Booster, predict: [0.1, 0.9], feature_names: %w[feature_1 feature_2])
        assets_class = Ltr::Inference::LocalReranker::ModelAssets
        allow(Ltr::Inference::LocalReranker).to receive(:model_fn)
          .and_return(assets_class.new(mock_model, [], Set.new, {}), assets_class.new(newer_model, [], Set.new, {}))

        result = Ltr::Inference::LocalReranker.call(items, config)

        expect(Ltr::Inference::LocalReranker).to have_received(:model_fn).once
        expect(result["items"].first["item"]).to eq("item_1")
      end
    end
  end
end
