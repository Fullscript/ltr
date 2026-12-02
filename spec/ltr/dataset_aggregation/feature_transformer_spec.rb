# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Features::FeatureTransformer do
  let(:all_features) { %w[view_count purchase_count bm25_name] }
  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      feature_transformations: feature_transformations,
      all_features: all_features
    )
  end

  describe ".call" do
    context "when no transformations are configured" do
      let(:feature_transformations) { {} }

      it "returns data unchanged" do
        data = [
          { view_count: 100, purchase_count: 10, product_id: "p1" },
        ]

        result = described_class.call(Ltr::Data::RowStore.from_rows(data), config: config).to_a

        expect(result.first[:view_count]).to eq(100)
        expect(result.first[:purchase_count]).to eq(10)
      end
    end

    context "with log1p transformation" do
      let(:feature_transformations) { { "log1p" => %w[view_count purchase_count] } }

      it "applies log(x + 1) to specified features" do
        data = [
          { view_count: 100, purchase_count: 10, bm25_name: 0.9, product_id: "p1" },
          { view_count: 0, purchase_count: 5, bm25_name: 0.7, product_id: "p2" },
        ]

        result = described_class.call(Ltr::Data::RowStore.from_rows(data), config: config).to_a

        expect(result[0][:view_count]).to be_within(0.001).of(Math.log(101))
        expect(result[0][:purchase_count]).to be_within(0.001).of(Math.log(11))
        expect(result[1][:view_count]).to eq(0.0)
        expect(result[1][:purchase_count]).to be_within(0.001).of(Math.log(6))
      end

      it "records a step only for a configured feature whose column is in the data" do
        data = [{ view_count: 100, bm25_name: 0.9, product_id: "p1" }]
        transformer = described_class.new(Ltr::Data::RowStore.from_rows(data), config: config)

        transformer.call

        expect(transformer.steps).to eq([{ "feature" => "view_count", "transform" => "log1p" }])
      end

      it "does not transform features not in the list" do
        data = [
          { view_count: 100, bm25_name: 0.9, product_id: "p1" },
        ]

        result = described_class.call(Ltr::Data::RowStore.from_rows(data), config: config).to_a

        expect(result.first[:bm25_name]).to eq(0.9)
        expect(result.first[:product_id]).to eq("p1")
      end

      it "skips features not present in a row" do
        data = [
          { view_count: 50, product_id: "p1" },
        ]

        result = described_class.call(Ltr::Data::RowStore.from_rows(data), config: config).to_a

        expect(result.first[:view_count]).to be_within(0.001).of(Math.log(51))
        expect(result.first).not_to have_key(:purchase_count)
      end

      it "preserves negative values unchanged" do
        data = [
          { view_count: -1, product_id: "p1" },
        ]

        result = described_class.call(Ltr::Data::RowStore.from_rows(data), config: config).to_a

        expect(result.first[:view_count]).to eq(-1)
      end

      it "handles nil values by skipping them" do
        data = [
          { view_count: nil, purchase_count: 5, product_id: "p1" },
        ]

        result = described_class.call(Ltr::Data::RowStore.from_rows(data), config: config).to_a

        expect(result.first[:view_count]).to be_nil
        expect(result.first[:purchase_count]).to be_within(0.001).of(Math.log(6))
      end
    end

    context "with sqrt transformation" do
      let(:feature_transformations) { { "sqrt" => %w[view_count purchase_count] } }

      it "applies square root to specified features" do
        data = [
          { view_count: 100, purchase_count: 9, bm25_name: 0.9, product_id: "p1" },
          { view_count: 0, purchase_count: 25, bm25_name: 0.7, product_id: "p2" },
        ]

        result = described_class.call(Ltr::Data::RowStore.from_rows(data), config: config).to_a

        expect(result[0][:view_count]).to eq(10.0)
        expect(result[0][:purchase_count]).to eq(3.0)
        expect(result[1][:view_count]).to eq(0.0)
        expect(result[1][:purchase_count]).to eq(5.0)
      end
    end

    context "with z_score transformation" do
      let(:feature_transformations) { { "z_score" => %w[view_count] } }

      it "standardizes values to zero mean and unit variance" do
        data = [
          { view_count: 10, product_id: "p1" },
          { view_count: 20, product_id: "p2" },
          { view_count: 30, product_id: "p3" },
        ]

        result = described_class.call(Ltr::Data::RowStore.from_rows(data), config: config).to_a

        expect(result[0][:view_count]).to be_within(0.001).of(-1.2247)
        expect(result[1][:view_count]).to be_within(0.001).of(0.0)
        expect(result[2][:view_count]).to be_within(0.001).of(1.2247)
      end

      it "returns 0.0 when all values are identical" do
        data = [
          { view_count: 5, product_id: "p1" },
          { view_count: 5, product_id: "p2" },
        ]

        result = described_class.call(Ltr::Data::RowStore.from_rows(data), config: config).to_a

        expect(result[0][:view_count]).to eq(0.0)
        expect(result[1][:view_count]).to eq(0.0)
      end

      it "skips non-numeric values" do
        data = [
          { view_count: 10, product_id: "p1" },
          { view_count: "bad", product_id: "p2" },
          { view_count: 30, product_id: "p3" },
        ]

        result = described_class.call(Ltr::Data::RowStore.from_rows(data), config: config).to_a

        expect(result[1][:view_count]).to eq("bad")
        expect(result[0][:view_count]).to be_a(Float)
        expect(result[2][:view_count]).to be_a(Float)
      end

      it "keeps NaN as NaN when the std is 0 for the other values" do
        data = [
          { view_count: 2.0, product_id: "p1" },
          { view_count: 2.0, product_id: "p2" },
          { view_count: Float::NAN, product_id: "p3" },
        ]

        result = described_class.call(Ltr::Data::RowStore.from_rows(data), config: config).to_a

        expect(result[0][:view_count]).to eq(0.0)
        expect(result[1][:view_count]).to eq(0.0)
        expect(result[2][:view_count].nan?).to be(true)
      end

      it "computes mean and std from the non-NaN values and keeps NaN as missing" do
        data = [
          { view_count: 1.0, product_id: "p1" },
          { view_count: Float::NAN, product_id: "p2" },
          { view_count: 3.0, product_id: "p3" },
        ]

        transformer = described_class.new(Ltr::Data::RowStore.from_rows(data), config: config)
        result = transformer.call.to_a

        expect(transformer.steps).to eq([{ "feature" => "view_count", "transform" => "z_score", "mean" => 2.0, "std" => 1.0 }])
        expect(result[0][:view_count]).to be_within(0.001).of(-1.0)
        expect(result[1][:view_count].nan?).to be(true)
        expect(result[2][:view_count]).to be_within(0.001).of(1.0)
        expect { JSON.generate(transformer.steps) }.not_to raise_error
      end

      it "adds no step and leaves the column as NaN when every value is NaN" do
        data = [
          { view_count: Float::NAN, product_id: "p1" },
          { view_count: Float::NAN, product_id: "p2" },
        ]

        transformer = described_class.new(Ltr::Data::RowStore.from_rows(data), config: config)
        result = transformer.call.to_a

        expect(transformer.steps).to eq([])
        expect(result.map { |row| row[:view_count].nan? }).to eq([true, true])
      end
    end

    context "with invalid inputs" do
      let(:feature_transformations) { { "log1p" => %w[view_count] } }

      it "rejects an array of rows" do
        expect do
          described_class.call([{ view_count: 10 }], config: config)
        end.to raise_error(ArgumentError, "Aggregated data must be a RowStore")
      end
    end

    context "with unknown transformation" do
      let(:feature_transformations) { { "unknown_transform" => %w[view_count] } }

      it "raises an error" do
        data = [{ view_count: 10 }]

        expect do
          described_class.call(Ltr::Data::RowStore.from_rows(data), config: config)
        end.to raise_error(ArgumentError, /Unknown feature transformation: unknown_transform/)
      end
    end
  end
end
