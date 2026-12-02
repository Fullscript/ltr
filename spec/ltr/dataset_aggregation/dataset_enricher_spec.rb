# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::DatasetEnricher do
  let(:dataset_data) do
    [
      { "qid" => 0, "user_query" => "vitamin d", "product_id" => "12345", "label" => 2, "split" => "train" },
      { "qid" => 0, "user_query" => "vitamin d", "product_id" => "67890", "label" => 1, "split" => "train" },
      { "qid" => 1, "user_query" => "protein powder", "product_id" => "12345", "label" => 1, "split" => "test" },
      { "qid" => 1, "user_query" => "protein powder", "product_id" => "11111", "label" => 3, "split" => "test" },
      { "qid" => 2, "user_query" => "creatine", "product_id" => "99999", "label" => 1, "split" => "test" },
    ]
  end

  let(:dataset) { Rover::DataFrame.new(dataset_data) }
  let(:config) { instance_double(Ltr::ConfigLoader, doc_id_field: "product_id") }

  let(:test_enricher_class) do
    Class.new(described_class) do
      def fetch_features(unique_doc_ids)
        features_data = unique_doc_ids.map do |product_id|
          {
            product_id: product_id,
            price: 29.99,
            price_per_serving: 1.0,
            ingredient_count: 5,
            ingredient_family_count: 3,
            refill_rate: 0.75,
          }
        end

        if features_data.empty?
          Rover::DataFrame.new({
            "product_id" => [],
            "price" => [],
            "price_per_serving" => [],
            "ingredient_count" => [],
            "ingredient_family_count" => [],
            "refill_rate" => [],
          })
        else
          Rover::DataFrame.new(features_data)
        end
      end
    end
  end

  let(:service) { test_enricher_class.new(dataset, config: config) }

  describe "#call" do
    context "when successful" do
      it "enriches the dataset with features" do
        result = service.call

        expect(result).to be_a(Rover::DataFrame)

        expect(result.vectors.keys).to include("price", "price_per_serving", "ingredient_count", "ingredient_family_count", "refill_rate")

        expect(result.vectors.keys).to include("qid", "user_query", "product_id", "label", "split")

        expect(result.size).to eq(dataset.size)

        result.each_row do |row|
          expect(row["price"]).to eq(29.99)
          expect(row["price_per_serving"]).to eq(1.0)
          expect(row["ingredient_count"]).to eq(5.0)
          expect(row["ingredient_family_count"]).to eq(3.0)
          expect(row["refill_rate"]).to eq(0.75)
        end
      end

      it "preserves original data while adding features" do
        result = service.call

        expect(result["qid"].to_a).to eq(dataset["qid"].to_a)
        expect(result["user_query"].to_a).to eq(dataset["user_query"].to_a)
        expect(result["label"].to_a).to eq(dataset["label"].to_a)
        expect(result["split"].to_a).to eq(dataset["split"].to_a)
      end

      it "leaves the ids as they are in the dataset" do
        result = service.call

        expect(result["product_id"].to_a).to eq(dataset_data.map { |row| row["product_id"] })
      end

      it "passes the unique ids to the subclass as they are" do
        received_ids = nil
        recording_class = Class.new(described_class) do
          define_method(:fetch_features) do |unique_ids|
            received_ids = unique_ids
            Rover::DataFrame.new({ "product_id" => unique_ids, "price" => unique_ids.map { 1.0 } })
          end
        end

        recording_class.new(dataset, config: config).call

        expect(received_ids).to eq(["12345", "67890", "11111", "99999"])
      end
    end

    context "when the config names doc_id as the id column" do
      let(:config) { instance_double(Ltr::ConfigLoader, doc_id_field: "doc_id") }
      let(:dataset_data) do
        [
          { "qid" => 0, "doc_id" => "12345", "label" => 2 },
          { "qid" => 0, "doc_id" => "67890", "label" => 1 },
        ]
      end
      let(:doc_id_enricher_class) do
        Class.new(described_class) do
          def fetch_features(unique_ids)
            Rover::DataFrame.new({ "doc_id" => unique_ids, "price" => unique_ids.map { 9.5 } })
          end
        end
      end

      it "joins the features on doc_id" do
        result = doc_id_enricher_class.new(dataset, config: config).call

        expect(result["doc_id"].to_a).to eq(["12345", "67890"])
        expect(result["price"].to_a).to eq([9.5, 9.5])
      end
    end

    context "when the ids are strings" do
      let(:dataset_data) do
        [
          { "qid" => 0, "product_id" => "sku-12", "label" => 2 },
          { "qid" => 0, "product_id" => "sku-34", "label" => 1 },
        ]
      end
      let(:string_enricher_class) do
        Class.new(described_class) do
          def fetch_features(unique_ids)
            Rover::DataFrame.new({ "product_id" => unique_ids, "price" => [1.0, 2.0] })
          end
        end
      end

      it "joins a string id as itself" do
        result = string_enricher_class.new(dataset, config: config).call

        expect(result["product_id"].to_a).to eq(["sku-12", "sku-34"])
        expect(result["price"].to_a).to eq([1.0, 2.0])
      end
    end

    context "when the features frame has Integer ids and the dataset ids are strings" do
      let(:dataset_data) do
        [
          { "qid" => 0, "product_id" => "12", "label" => 2 },
          { "qid" => 0, "product_id" => "34", "label" => 1 },
          { "qid" => 1, "product_id" => "12", "label" => 3 },
        ]
      end
      let(:integer_enricher_class) do
        Class.new(described_class) do
          def fetch_features(_unique_ids)
            Rover::DataFrame.new({ "product_id" => [34, 12], "price" => [3.5, 1.5] })
          end
        end
      end

      it "joins them as strings and puts each feature on the right rows" do
        result = integer_enricher_class.new(dataset, config: config).call

        expect(result["product_id"].to_a).to eq(["12", "34", "12"])
        expect(result["price"].to_a).to eq([1.5, 3.5, 1.5])
      end
    end

    context "when the features frame has Integer ids and a nil" do
      let(:dataset_data) do
        [
          { "qid" => 0, "product_id" => "12", "label" => 2 },
          { "qid" => 0, "product_id" => "34", "label" => 1 },
        ]
      end
      let(:nil_id_enricher_class) do
        Class.new(described_class) do
          def fetch_features(_unique_ids)
            Rover::DataFrame.new({ "product_id" => Rover::Vector.new([12, nil, 34], type: :object), "price" => [1.5, 9.9, 3.5] })
          end
        end
      end

      it "skips the nil id" do
        result = nil_id_enricher_class.new(dataset, config: config).call

        expect(result["product_id"].to_a).to eq(["12", "34"])
        expect(result["price"].to_a).to eq([1.5, 3.5])
      end
    end

    context "when the features frame has Float ids" do
      let(:dataset_data) { [{ "qid" => 0, "product_id" => "12", "label" => 2 }] }
      let(:float_enricher_class) do
        Class.new(described_class) do
          def fetch_features(_unique_ids)
            Rover::DataFrame.new({ "product_id" => [12.0, nil], "price" => [1.0, 2.0] })
          end
        end
      end

      it "raises an error naming the column and the type" do
        expect { float_enricher_class.new(dataset, config: config).call }.to raise_error(
          ArgumentError,
          "Enricher ids for column 'product_id' are Float. Cast the ids to Integer or String."
        )
      end
    end

    context "when no features are found" do
      let(:empty_enricher_class) do
        Class.new(described_class) do
          def fetch_features(unique_doc_ids)
            Rover::DataFrame.new({
              "product_id" => [],
              "price" => [],
              "price_per_serving" => [],
              "ingredient_count" => [],
              "ingredient_family_count" => [],
              "refill_rate" => [],
            })
          end
        end
      end

      let(:service) { empty_enricher_class.new(dataset, config: config) }

      it "returns the original dataset and logs at info" do
        allow(Ltr.config.logger).to receive(:info)
        allow(Ltr.config.logger).to receive(:warn)

        expect(service.call).to be(dataset)
        expect(Ltr.config.logger).to have_received(:info).with("DatasetEnricher: No features found, returning original dataset")
        expect(Ltr.config.logger).not_to have_received(:warn)
      end
    end

    context "when the dataset has no doc ids and the subclass returns features anyway" do
      let(:dataset) { Rover::DataFrame.new([{ "qid" => 0, "product_id" => nil, "label" => 1 }]) }
      let(:service) { nonempty_enricher_class.new(dataset, config: config) }
      let(:nonempty_enricher_class) do
        Class.new(described_class) do
          def fetch_features(_unique_doc_ids)
            Rover::DataFrame.new({ "product_id" => ["a"], "price" => [1.0] })
          end
        end
      end

      it "returns the original dataset and logs at info" do
        allow(Ltr.config.logger).to receive(:info)
        allow(Ltr.config.logger).to receive(:warn)

        expect(service.call).to be(dataset)
        expect(Ltr.config.logger).to have_received(:info).with("DatasetEnricher: No features found, returning original dataset")
        expect(Ltr.config.logger).not_to have_received(:warn)
      end
    end

    context "when the features match none of the dataset ids" do
      let(:other_ids_enricher_class) do
        Class.new(described_class) do
          def fetch_features(_unique_doc_ids)
            Rover::DataFrame.new({ "product_id" => [1, 2, 2], "price" => [1.0, 2.0, 3.0] })
          end
        end
      end

      it "raises an error with the counts" do
        expect { other_ids_enricher_class.new(dataset, config: config).call }.to raise_error(
          Ltr::InvalidDatasetError,
          /none of the 4 doc ids in 'product_id' matched the 2 ids in the features frame\. Check that the host has the rows.*`dataset_enricher\.class`/
        )
      end
    end

    context "when the features match some of the dataset ids" do
      let(:partial_enricher_class) do
        Class.new(described_class) do
          def fetch_features(_unique_doc_ids)
            Rover::DataFrame.new({ "product_id" => ["12345"], "price" => [1.0] })
          end
        end
      end

      it "logs how many ids matched" do
        allow(Ltr.config.logger).to receive(:info)

        partial_enricher_class.new(dataset, config: config).call

        expect(Ltr.config.logger).to have_received(:info).with("DatasetEnricher: matched 1 of 4 doc ids in 'product_id'")
      end
    end

    context "when dataset is not a DataFrame" do
      let(:invalid_dataset) { "not a dataframe" }
      let(:service) { test_enricher_class.new(invalid_dataset, config: config) }

      it "raises an error" do
        expect { service.call }.to raise_error(ArgumentError, "Dataset must be a Rover::DataFrame with 'product_id' column. Got: String")
      end
    end

    context "when the dataset lacks the configured id column" do
      let(:invalid_dataset_data) do
        [
          { "qid" => 0, "user_query" => "vitamin d", "label" => 2 },
        ]
      end
      let(:invalid_dataset) { Rover::DataFrame.new(invalid_dataset_data) }
      let(:service) { test_enricher_class.new(invalid_dataset, config: config) }

      it "raises an error" do
        expect { service.call }.to raise_error(ArgumentError, "Dataset must be a Rover::DataFrame with 'product_id' column. Got: Rover::DataFrame")
      end
    end

    context "when the features hold the same product_id twice" do
      let(:duplicate_enricher_class) do
        Class.new(described_class) do
          def fetch_features(_unique_doc_ids)
            Rover::DataFrame.new([
              { product_id: "12345", price: 10.0 },
              { product_id: "12345", price: 99.0 },
              { product_id: "67890", price: 20.0 },
            ])
          end
        end
      end
      let(:logger) { instance_double(Logger, warn: nil, info: nil) }

      before { allow(Ltr.config).to receive(:logger).and_return(logger) }

      it "keeps the dataset row count and uses the first row for each product_id" do
        result = duplicate_enricher_class.new(dataset, config: config).call

        expect(result.size).to eq(5)
        expect(result[result["product_id"] == "12345"]["price"].to_a).to eq([10.0, 10.0])
      end

      it "warns with the duplicate count and the duplicated ids" do
        duplicate_enricher_class.new(dataset, config: config).call

        expect(logger).to have_received(:warn).with(/1 duplicate product_id row.*12345/)
      end

      it "does not warn when the features have no duplicate product_id" do
        test_enricher_class.new(dataset, config: config).call

        expect(logger).not_to have_received(:warn)
      end
    end

    context "when a feature column has the same name as a dataset column" do
      let(:clashing_enricher_class) do
        Class.new(described_class) do
          def fetch_features(unique_doc_ids)
            Rover::DataFrame.new({ "product_id" => unique_doc_ids, "label" => unique_doc_ids.map { 1.0 } })
          end
        end
      end

      it "raises instead of overwriting the dataset column" do
        expect { clashing_enricher_class.new(dataset, config: config).call }.to raise_error(ArgumentError, /label/)
      end

      it "leaves the dataset doc ids as they were when it raises" do
        string_id_dataset = Rover::DataFrame.new({ "product_id" => ["p01-23", Float::NAN, "12345"], "label" => [1, 2, 3] })

        expect { clashing_enricher_class.new(string_id_dataset, config: config).call }.to raise_error(ArgumentError, /label/)
        expect(string_id_dataset["product_id"].to_a.values_at(0, 2)).to eq(["p01-23", "12345"])
        expect(string_id_dataset["product_id"].to_a[1]).to be_nan
      end
    end
  end

  describe "#fetch_features" do
    context "when called on base class" do
      let(:base_service) { described_class.new(dataset, config: config) }

      it "raises NotImplementedError" do
        expect { base_service.call }.to raise_error(NotImplementedError, "Subclasses must implement fetch_features method")
      end
    end
  end

  context "when some rows have no product_id" do
    let(:dataset) do
      Rover::DataFrame.new([
        { "qid" => 0, "product_id" => "5", "label" => 2 },
        { "qid" => 0, "product_id" => nil, "label" => 1 },
        { "qid" => 1, "product_id" => "7", "label" => 1 },
      ])
    end

    it "fetches features only for the rows that have one and keeps the others" do
      fetched_ids = nil
      enricher_class = Class.new(described_class) do
        define_method(:fetch_features) do |unique_doc_ids|
          fetched_ids = unique_doc_ids
          Rover::DataFrame.new({ "product_id" => unique_doc_ids, "price" => unique_doc_ids.map { |id| id.to_i * 2.0 } })
        end
      end

      result = enricher_class.new(dataset, config: config).call

      expect(fetched_ids).to contain_exactly("5", "7")
      expect(result.to_a.map { |row| row["label"] }).to eq([2, 1, 1])
      expect(result.to_a.map { |row| row["price"] }.values_at(0, 2)).to eq([10.0, 14.0])
      expect(result.to_a[1]["price"]).to be_nan
      expect(result["product_id"].to_a).to eq(["5", nil, "7"])
    end
  end

  context "when a feature value is nil" do
    let(:dataset) { Rover::DataFrame.new([{ "product_id" => "1", "label" => 1 }, { "product_id" => "2", "label" => 1 }]) }

    def enriched_prices(prices)
      enricher_class = Class.new(described_class) do
        define_method(:fetch_features) do |_unique_doc_ids|
          Rover::DataFrame.new({ "product_id" => ["1", "2"], "price" => prices })
        end
      end
      enricher_class.new(dataset, config: config).call["price"].to_a
    end

    it "keeps NaN for a float column" do
      expect(enriched_prices([1.5, nil])[1]).to be_nan
    end

    it "turns nil into NaN for an object column" do
      prices = enriched_prices(Rover::Vector.new([1.5, nil], type: :object))

      expect(prices[0]).to eq(1.5)
      expect(prices[1]).to be_nan
    end
  end

  context "when a feature column holds text" do
    let(:dataset) do
      Rover::DataFrame.new([
        { "product_id" => "1", "label" => 1 },
        { "product_id" => "2", "label" => 1 },
        { "product_id" => "3", "label" => 1 },
      ])
    end

    def enrich(columns)
      enricher_class = Class.new(described_class) do
        define_method(:fetch_features) do |unique_doc_ids|
          Rover::DataFrame.new({ "product_id" => unique_doc_ids.first(2) }.merge(columns))
        end
      end
      enricher_class.new(dataset, config: config).call
    end

    it "keeps a text column as strings and leaves a float column as floats" do
      result = enrich("brand" => ["acme", "zeta"], "popularity" => [1.0, 2.5])

      expect(result["brand"].to_a).to eq(["acme", "zeta", nil])
      expect(result["popularity"].to_a.first(2)).to eq([1.0, 2.5])
    end

    it "turns a blank string and the NaN string into nil" do
      result = enrich("brand" => ["acme", "NaN"])

      expect(result["brand"].to_a).to eq(["acme", nil, nil])
    end

    it "keeps a string column of numbers as strings" do
      result = enrich("size" => ["1.5", "2"])

      expect(result["size"].to_a).to eq(["1.5", "2", nil])
    end

    it "keeps a text column that has a leading digit as strings" do
      result = enrich("code" => ["12abc", "3x"])

      expect(result["code"].to_a).to eq(["12abc", "3x", nil])
    end

    it "keeps a text column whose first value is nil as strings" do
      result = enrich("brand" => [nil, "acme"])

      expect(result["brand"].to_a).to eq([nil, "acme", nil])
    end

    it "turns every non-missing value of a column that mixes strings with numbers into a string" do
      result = enrich("mixed" => ["acme", 1.5])

      expect(result["mixed"].to_a).to eq(["acme", "1.5", nil])
    end

    it "turns an Integer into a string when another value is text" do
      result = enrich("mixed" => [2, "a"])

      expect(result["mixed"].to_a).to eq(["2", "a", nil])
    end

    it "does not warn for a column that mixes strings with numbers" do
      allow(Ltr.config.logger).to receive(:warn)

      enrich("mixed" => ["acme", 1.5])

      expect(Ltr.config.logger).not_to have_received(:warn).with(/mixed/)
    end

    it "keeps a column of numbers as floats" do
      result = enrich("price" => [1.5, 2.5])

      expect(result["price"].to_a.first(2)).to eq([1.5, 2.5])
    end

    it "turns the NaN string in a column of numbers into NaN without a warning" do
      allow(Ltr.config.logger).to receive(:warn)

      result = enrich("price" => [1.5, "NaN"])

      expect(result["price"].to_a.first).to eq(1.5)
      expect(result["price"].to_a[1]).to be_nan
      expect(Ltr.config.logger).not_to have_received(:warn).with(/price/)
    end

    it "turns a blank string in a column of numbers into NaN without a warning" do
      allow(Ltr.config.logger).to receive(:warn)

      result = enrich("price" => [1.5, ""])

      expect(result["price"].to_a[1]).to be_nan
      expect(Ltr.config.logger).not_to have_received(:warn).with(/price/)
    end

    it "makes blank strings of a column with only blank and NaN strings" do
      result = enrich("brand" => ["", "NaN"])

      expect(result["brand"].to_a.first(2)).to eq(["", ""])
    end

    it "treats a blank string as missing in a text column" do
      result = enrich("brand" => ["acme", ""])

      expect(result["brand"].to_a).to eq(["acme", nil, nil])
    end

    it "keeps NaN for a column that is nil in every row" do
      result = enrich("popularity" => [nil, nil])

      expect(result["popularity"].to_a).to all(be_nan)
    end
  end
end
