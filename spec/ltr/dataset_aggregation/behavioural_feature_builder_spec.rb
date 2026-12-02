# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::DatasetBuilder::BehaviouralFeatureBuilder do
  def build_context(conversion_features: [])
    Ltr::DatasetAggregation::DatasetBuilder::Context.new(
      instance_double(Ltr::ConfigLoader, dataset_builder: { "conversion_features" => conversion_features }),
      query_id_field: "query_id",
      doc_id_field: "product_id",
      hit_ids_field: "query_response_hit_ids",
      split_ratios: Ltr::DatasetAggregation::DatasetBuilder::Context::DEFAULT_SPLIT_RATIOS,
      should_shuffle_data: false,
      random_seed: 123,
      additional_qid_fields: [],
      cascade_actions: [],
      conversion_rate_targets: [],
      min_documents_per_query: 2
    )
  end

  describe "#call" do
    it "sums _count features across every train query a doc appears under" do
      context = build_context
      data = Ltr::Data::RowStore.from_rows([
        { qid: 0, product_id: "prodA", view_count: 2, split: "train" },
        { qid: 1, product_id: "prodA", view_count: 3, split: "train" },
        { qid: 2, product_id: "prodA", view_count: 7, split: "val" },
        { qid: 3, product_id: "prodB", view_count: 4, split: "test" },
      ])

      result = described_class.new(context).call(data)

      expect(result.pluck(:view_count)).to eq([5, 5, 5, nil])
    end

    it "keeps 0 for a train doc with no engagement" do
      context = build_context
      data = Ltr::Data::RowStore.from_rows([
        { qid: 0, product_id: "prodA", view_count: 0, split: "train" },
        { qid: 1, product_id: "prodB", view_count: 0, split: "test" },
      ])

      result = described_class.new(context).call(data)

      expect(result.pluck(:view_count)).to eq([0, nil])
    end

    it "computes configured conversion_features from the summed counts" do
      context = build_context(conversion_features: [
        { "name" => "cart_conversion", "numerator" => "add_to_cart_count", "denominator" => "view_count" },
      ])
      data = Ltr::Data::RowStore.from_rows([
        { qid: 0, product_id: "prodA", view_count: 4, add_to_cart_count: 2, split: "train" },
      ])

      result = described_class.new(context).call(data)

      expect(result.pluck(:cart_conversion)).to eq([0.5])
    end

    context "with a doc that has no train rows" do
      let(:conversion_features) do
        [{ "name" => "cart_conversion", "numerator" => "add_to_cart_count", "denominator" => "view_count" }]
      end
      let(:context) { build_context(conversion_features: conversion_features) }

      it "keeps nil in its rows and saves its val plus test total as the fallback" do
        data = Ltr::Data::RowStore.from_rows([
          { qid: 0, product_id: "prodA", view_count: 2, add_to_cart_count: 1, split: "train" },
          { qid: 1, product_id: "prodB", view_count: 3, add_to_cart_count: 1, split: "val" },
          { qid: 2, product_id: "prodB", view_count: 5, add_to_cart_count: 0, split: "test" },
        ])

        result = described_class.new(context).call(data)

        expect(result.pluck(:view_count)).to eq([2, nil, nil])
        expect(context.fallback_feature_totals).to eq(
          "prodB" => { "view_count" => 8, "add_to_cart_count" => 1, "cart_conversion" => 0.125 }
        )
      end

      it "has no fallback entry for a doc with train rows, and its rows keep the train total" do
        data = Ltr::Data::RowStore.from_rows([
          { qid: 0, product_id: "prodA", view_count: 2, add_to_cart_count: 1, split: "train" },
          { qid: 1, product_id: "prodA", view_count: 9, add_to_cart_count: 9, split: "test" },
        ])

        result = described_class.new(context).call(data)

        expect(result.pluck(:view_count)).to eq([2, 2])
        expect(result.pluck(:cart_conversion)).to eq([0.5, 0.5])
        expect(context.fallback_feature_totals).to eq({})
      end

      it "adds a fallback conversion ratio only when the val and test denominator is above 0" do
        data = Ltr::Data::RowStore.from_rows([
          { qid: 0, product_id: "prodB", view_count: 4, add_to_cart_count: 1, split: "val" },
          { qid: 1, product_id: "prodC", view_count: 0, add_to_cart_count: 0, split: "test" },
        ])

        described_class.new(context).call(data)

        expect(context.fallback_feature_totals.fetch("prodB")).to include("cart_conversion" => 0.25)
        expect(context.fallback_feature_totals.fetch("prodC")).not_to have_key("cart_conversion")
      end
    end

    context "when a conversion feature input is missing" do
      let(:conversion_features) do
        [{ "name" => "cart_conversion", "numerator" => "add_to_cart_count", "denominator" => "view_count" }]
      end

      before { allow(Ltr.config.logger).to receive(:warn) }

      it "skips the feature and warns about the denominator" do
        data = Ltr::Data::RowStore.from_rows([{ qid: 0, product_id: "prodA", add_to_cart_count: 2 }])

        result = described_class.new(build_context(conversion_features: conversion_features)).call(data)

        expect(result.keys).not_to include(:cart_conversion)
        expect(Ltr.config.logger).to have_received(:warn)
          .with("conversion_features: denominator 'view_count' not found in features for 'cart_conversion'")
      end

      it "skips the feature and warns about the numerator" do
        data = Ltr::Data::RowStore.from_rows([{ qid: 0, product_id: "prodA", view_count: 4 }])

        result = described_class.new(build_context(conversion_features: conversion_features)).call(data)

        expect(result.keys).not_to include(:cart_conversion)
        expect(Ltr.config.logger).to have_received(:warn)
          .with("conversion_features: numerator 'add_to_cart_count' not found in features for 'cart_conversion'")
      end
    end
  end
end
