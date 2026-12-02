# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::DatasetFinalizer do
  let(:cascade_cutoff) { false }
  let(:min_documents_per_query) { 3 }
  let(:label_transformer) { "Ltr::DatasetAggregation::SqrtLabelTransformer" }
  let(:label_transformer_settings) { {} }
  let(:feature_transformations) { {} }
  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      seed: 123,
      debug_mode?: false,
      custom_filters: nil,
      hit_ids_field: "query_response_hit_ids",
      query_id_field: "query_id",
      doc_id_field: "product_id",
      dataset_builder: {
        "conversion_rate_targets" => [{ "name" => "ctr", "numerator" => "view_count", "weight" => 1.0, "nu" => 10.0 }],
        "min_documents_per_query" => min_documents_per_query,
        "should_shuffle_data" => false,
        "split_ratios" => { "train" => 0.5, "val" => 0.0, "test" => 0.5 },
        "cascade_cutoff" => cascade_cutoff,
      },
      label_transformer: label_transformer,
      label_transformer_settings: label_transformer_settings,
      feature_engineering: [],
      feature_transformations: feature_transformations
    )
  end
  let(:context) { Ltr::DatasetAggregation::DatasetBuilder::Context.build(config) }

  let(:real_rows) do
    [
      { qid: 0, user_query: "shoes", product_id: "a", original_position: 1, impression_count: 3, view_count: 2, bm25_name: 0.9 },
      { qid: 0, user_query: "shoes", product_id: "b", original_position: 2, impression_count: 3, view_count: 0, bm25_name: 0.5 },
      { qid: 1, user_query: "hats", product_id: "c", original_position: 1, impression_count: 1, view_count: 1, bm25_name: 0.7 },
      { qid: 1, user_query: "hats", product_id: "d", original_position: 2, impression_count: 1, view_count: 0, bm25_name: 0.2 },
    ]
  end
  let(:negative) do
    { qid: 0, user_query: "shoes", product_id: "z", original_position: 9, impression_count: 0, view_count: 0, bm25_name: 0.1 }
  end

  def finalize(rows)
    described_class.call(context, Ltr::Data::RowStore.from_rows(rows.map(&:dup)), debug_mode: true)
  end

  def labels_by_doc(dataset)
    dataset[:product_id].to_a.zip(dataset[:raw_label].to_a, dataset[:label].to_a).to_h { |doc, raw, label| [doc, [raw, label]] }
  end

  it "labels a zero-impression negative 0 instead of the prior" do
    expect(labels_by_doc(finalize(real_rows + [negative]))["z"]).to eq([0.0, 0.0])
  end

  context "when no group is filtered out" do
    let(:min_documents_per_query) { 2 }

    it "computes the real rows' labels as if the negatives were absent" do
      expect(labels_by_doc(finalize(real_rows + [negative])).except("z")).to eq(labels_by_doc(finalize(real_rows)))
    end

    it "leaves the fallback feature totals empty in debug mode" do
      finalize(real_rows)

      expect(context.fallback_feature_totals).to eq({})
    end
  end

  it "counts negatives toward min_documents_per_query" do
    expect(finalize(real_rows + [negative])[:product_id].to_a).to contain_exactly("a", "b", "z")
  end

  context "when a middle query falls below min_documents_per_query" do
    let(:min_documents_per_query) { 2 }
    let(:lone_row) do
      { qid: 1, user_query: "boots", product_id: "e", original_position: 1, impression_count: 1, view_count: 1, bm25_name: 0.3 }
    end

    it "renumbers the kept queries from 1 with no gaps" do
      rows = real_rows.map { |row| (row[:qid] == 1) ? row.merge(qid: 2) : row } + [lone_row]
      dataset = finalize(rows)

      expect(dataset[:product_id].to_a.zip(dataset[:qid].to_a).to_h).to eq("a" => 1, "b" => 1, "c" => 2, "d" => 2)
    end
  end

  context "with the per-query k-means transformer" do
    let(:label_transformer) { "Ltr::DatasetAggregation::PerQueryKMeansLabelTransformer" }

    it "bins the examined rows only, so a negative ties with the lowest examined doc at 0" do
      labels = labels_by_doc(finalize(real_rows + [negative]))

      expect(labels.transform_values(&:last)).to eq("a" => 1, "b" => 0, "z" => 0.0)
    end

    context "with an offset" do
      let(:label_transformer_settings) { { "offset" => 1 } }

      it "puts a negative below the lowest examined doc" do
        labels = labels_by_doc(finalize(real_rows + [negative]))

        expect(labels.transform_values(&:last)).to eq("a" => 2, "b" => 1, "z" => 0.0)
      end
    end
  end

  context "with the per-query min-max transformer" do
    let(:label_transformer) { "Ltr::DatasetAggregation::PerQueryMinMaxLabelTransformer" }

    it "rescales the examined rows only, so a negative ties with the lowest examined doc at 0" do
      labels = labels_by_doc(finalize(real_rows + [negative]))

      expect(labels.transform_values(&:last)).to eq("a" => 1.0, "b" => 0.0, "z" => 0.0)
    end

    context "with a range starting above 0" do
      let(:label_transformer_settings) { { "range" => [1, 2] } }

      it "puts a negative below the lowest examined doc" do
        labels = labels_by_doc(finalize(real_rows + [negative]))

        expect(labels.transform_values(&:last)).to eq("a" => 2.0, "b" => 1.0, "z" => 0.0)
      end
    end
  end

  context "with feature transformations" do
    let(:feature_transformations) { { "log1p" => ["view_count"], "z_score" => ["view_count"] } }
    let(:min_documents_per_query) { 2 }

    before { allow(config).to receive(:all_features).and_return(["view_count", "bm25_name"]) }

    it "leaves the applied steps on the context, with the z-score stats fitted after the log1p" do
      finalize(real_rows)

      logged = real_rows.map { |row| Math.log(row[:view_count] + 1) }
      mean = logged.sum / logged.size
      std = Math.sqrt(logged.sum { |v| (v - mean)**2 } / logged.size)
      expect(context.feature_transform_steps).to eq([
        { "feature" => "view_count", "transform" => "log1p" },
        { "feature" => "view_count", "transform" => "z_score", "mean" => mean, "std" => std },
      ])
    end
  end
end
