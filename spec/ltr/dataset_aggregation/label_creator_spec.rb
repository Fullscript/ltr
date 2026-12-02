# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::DatasetBuilder::LabelCreator do
  def build_context(conversion_rate_targets:)
    Ltr::DatasetAggregation::DatasetBuilder::Context.new(
      instance_double(Ltr::ConfigLoader),
      query_id_field: "query_id",
      doc_id_field: "product_id",
      hit_ids_field: "query_response_hit_ids",
      split_ratios: Ltr::DatasetAggregation::DatasetBuilder::Context::DEFAULT_SPLIT_RATIOS,
      should_shuffle_data: false,
      random_seed: 123,
      additional_qid_fields: [],
      cascade_actions: [],
      conversion_rate_targets: conversion_rate_targets,
      min_documents_per_query: 2
    )
  end

  def row(qid:, product_id:, impression_count:, **counts)
    { qid: qid, product_id: product_id, impression_count: impression_count, **counts }
  end

  describe "#call" do
    it "computes raw_label as the weighted sum of smoothed rates" do
      rate_targets = [
        { "name" => "cvr", "numerator" => "purchase_count", "weight" => 1.0, "nu" => 1.0 },
        { "name" => "ctr", "numerator" => "view_count", "weight" => 0.1, "nu" => 1.0 },
      ]
      context = build_context(conversion_rate_targets: rate_targets)
      data = Ltr::Data::RowStore.from_rows([
        row(qid: 0, product_id: "prodA", impression_count: 1, purchase_count: 1, view_count: 0),
        row(qid: 0, product_id: "prodB", impression_count: 1, purchase_count: 0, view_count: 1),
      ])

      result = described_class.new(context).call(data)

      prod_a = result.to_a.find { |r| r[:product_id] == "prodA" }
      expect(prod_a[:raw_label]).to be_within(0.0001).of(0.775)
    end

    it "pulls a sparse cell's rate toward the global prior mean" do
      rate_targets = [{ "name" => "cvr", "numerator" => "purchase_count", "weight" => 1.0, "nu" => 50.0 }]
      context = build_context(conversion_rate_targets: rate_targets)
      rows = (1..9).map { |i| row(qid: i, product_id: "prod#{i}", impression_count: 100, purchase_count: 50) }
      rows << row(qid: 10, product_id: "prodSparse", impression_count: 1, purchase_count: 0)
      data = Ltr::Data::RowStore.from_rows(rows)

      result = described_class.new(context).call(data)

      sparse_row = result.to_a.find { |r| r[:product_id] == "prodSparse" }
      expect(sparse_row[:raw_label]).to be_within(0.01).of(0.4897)
    end

    it "derives mu globally as total numerator over total denominator" do
      rate_targets = [{ "name" => "cvr", "numerator" => "purchase_count", "weight" => 1.0, "nu" => 10.0 }]
      context = build_context(conversion_rate_targets: rate_targets)
      data = Ltr::Data::RowStore.from_rows([
        row(qid: 0, product_id: "prodA", impression_count: 4, purchase_count: 1),
        row(qid: 1, product_id: "prodB", impression_count: 6, purchase_count: 2),
      ])

      result = described_class.new(context).call(data)

      prod_a = result.to_a.find { |r| r[:product_id] == "prodA" }
      expect(prod_a[:raw_label]).to be_within(0.0001).of((1 + 3.0) / (4 + 3.0 + 7.0))
    end

    it "leaves impression_count on the row after computing the target" do
      rate_targets = [{ "name" => "cvr", "numerator" => "purchase_count", "weight" => 1.0, "nu" => 1.0 }]
      context = build_context(conversion_rate_targets: rate_targets)
      data = Ltr::Data::RowStore.from_rows([
        row(qid: 0, product_id: "prodA", impression_count: 1, purchase_count: 1),
      ])

      result = described_class.new(context).call(data)

      expect(result.keys).to include(:impression_count)
      expect(result.to_a.first[:impression_count]).to eq(1)
    end

    it "holds numerator <= impressions end-to-end, including the repeat-action-in-one-session case" do
      rate_targets = [{ "name" => "ctr", "numerator" => "view_count", "weight" => 1.0, "nu" => 1.0 }]
      context = Ltr::DatasetAggregation::DatasetBuilder::Context.new(
        instance_double(Ltr::ConfigLoader),
        query_id_field: "query_id",
        doc_id_field: "product_id",
        hit_ids_field: "query_response_hit_ids",
        split_ratios: Ltr::DatasetAggregation::DatasetBuilder::Context::DEFAULT_SPLIT_RATIOS,
        should_shuffle_data: false,
        random_seed: 123,
        additional_qid_fields: [],
        cascade_actions: %w[view],
        conversion_rate_targets: rate_targets,
        min_documents_per_query: 1
      )
      record = {
        "query_id" => "q1",
        "user_query" => "query1",
        "timestamp" => Time.utc(2025, 1, 1),
        "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 0.9 } } },
        "query_response_hit_ids" => %w[prodA],
        "events" => [
          { "action_name" => "view", "product_id" => "prodA" },
          { "action_name" => "view", "product_id" => "prodA" },
          { "action_name" => "view", "product_id" => "prodA" },
        ],
      }

      query_aggregated = Ltr::DatasetAggregation::DatasetBuilder::QueryAggregator.new(context).call([record])
      aggregated = Ltr::DatasetAggregation::DatasetBuilder::UserQueryAggregator.new(context).call(query_aggregated)
      prod_a = aggregated.to_a.find { |r| r[:product_id] == "prodA" }
      expect(prod_a[:view_count]).to eq(1)
      expect(prod_a[:impression_count]).to eq(1)

      result = described_class.new(context).call(aggregated)
      result_row = result.to_a.find { |r| r[:product_id] == "prodA" }
      expect(result_row[:raw_label]).to be_within(0.0001).of(1.0)
    end

    it "supports a rate configured with a non-default denominator" do
      rate_targets = [{ "name" => "custom_cvr", "numerator" => "purchase_count", "denominator" => "view_count", "weight" => 1.0, "nu" => 1.0 }]
      context = build_context(conversion_rate_targets: rate_targets)
      data = Ltr::Data::RowStore.from_rows([
        row(qid: 0, product_id: "prodA", impression_count: 100, view_count: 4, purchase_count: 1),
        row(qid: 1, product_id: "prodB", impression_count: 100, view_count: 6, purchase_count: 2),
      ])

      result = described_class.new(context).call(data)

      prod_a = result.to_a.find { |r| r[:product_id] == "prodA" }
      expect(prod_a[:raw_label]).to be_within(0.0001).of((1 + 0.3) / (4 + 0.3 + 0.7))
    end

    it "defaults a missing numerator/denominator column to 0 rather than erroring" do
      rate_targets = [{ "name" => "atcr", "numerator" => "add_to_cart_count", "weight" => 1.0, "nu" => 1.0 }]
      context = build_context(conversion_rate_targets: rate_targets)
      data = Ltr::Data::RowStore.from_rows([
        row(qid: 0, product_id: "prodA", impression_count: 1),
      ])

      expect(context.logger).to receive(:warn).with(/column 'add_to_cart_count' not found/)
      result = described_class.new(context).call(data)

      expect(result.to_a.first[:raw_label]).to be_within(0.0001).of(0.0)
    end

    it "raises when a rate violates numerator <= denominator and allow_invariant_violation is unset" do
      rate_targets = [{ "name" => "custom_cvr", "numerator" => "purchase_count", "denominator" => "view_count", "weight" => 1.0, "nu" => 1.0 }]
      context = build_context(conversion_rate_targets: rate_targets)
      data = Ltr::Data::RowStore.from_rows([
        row(qid: 0, product_id: "prodA", impression_count: 10, view_count: 1, purchase_count: 5),
      ])

      expect { described_class.new(context).call(data) }.to raise_error(ArgumentError, /numerator.*exceeds denominator/)
    end

    it "logs a warning instead of raising when allow_invariant_violation is true" do
      rate_targets = [{ "name" => "custom_cvr", "numerator" => "purchase_count", "denominator" => "view_count", "weight" => 1.0, "nu" => 1.0, "allow_invariant_violation" => true }]
      context = build_context(conversion_rate_targets: rate_targets)
      data = Ltr::Data::RowStore.from_rows([
        row(qid: 0, product_id: "prodA", impression_count: 10, view_count: 1, purchase_count: 5),
      ])

      expect(context.logger).to receive(:warn).with(/violate numerator <= denominator/)
      expect { described_class.new(context).call(data) }.not_to raise_error
    end
  end
end
