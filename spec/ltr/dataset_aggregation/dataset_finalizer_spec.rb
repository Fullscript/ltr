# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::DatasetFinalizer do
  let(:cascade_cutoff) { false }
  let(:min_documents_per_query) { 3 }
  let(:label_transformer) { "Ltr::DatasetAggregation::SqrtLabelTransformer" }
  let(:label_transformer_settings) { {} }
  let(:feature_transformations) { {} }
  let(:feature_engineering) { [] }
  let(:conversion_rate_targets) { [{ "name" => "ctr", "numerator" => "view_count", "weight" => 1.0, "nu" => 10.0 }] }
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
        "conversion_rate_targets" => conversion_rate_targets,
        "min_documents_per_query" => min_documents_per_query,
        "should_shuffle_data" => false,
        "split_ratios" => { "train" => 0.5, "val" => 0.0, "test" => 0.5 },
        "cascade_cutoff" => cascade_cutoff,
      },
      label_transformer: label_transformer,
      label_transformer_settings: label_transformer_settings,
      feature_engineering: feature_engineering,
      feature_transformations: feature_transformations
    )
  end
  let(:context) { Ltr::DatasetAggregation::DatasetBuilder::Context.build(config) }

  let(:real_rows) do
    [
      { qid: 0, user_query: "shoes", product_id: "a", query_length_tokens: 1, original_position: 1, impression_count: 3, view_count: 2, bm25_name: 0.9, bm25_fields_matched: 1 },
      { qid: 0, user_query: "shoes", product_id: "b", query_length_tokens: 1, original_position: 2, impression_count: 3, view_count: 0, bm25_name: 0.5, bm25_fields_matched: 1 },
      { qid: 1, user_query: "hats", product_id: "c", query_length_tokens: 1, original_position: 1, impression_count: 1, view_count: 1, bm25_name: 0.7, bm25_fields_matched: 1 },
      { qid: 1, user_query: "hats", product_id: "d", query_length_tokens: 1, original_position: 2, impression_count: 1, view_count: 0, bm25_name: 0.2, bm25_fields_matched: 1 },
    ]
  end
  let(:negative) do
    { qid: 0, user_query: "shoes", product_id: "z", query_length_tokens: 1, original_position: 9, impression_count: 0, view_count: 0, bm25_name: 0.1, bm25_fields_matched: 1 }
  end

  def finalize(rows)
    described_class.call(context, Ltr::Data::RowStore.from_rows(rows.map(&:dup)), debug_mode: true)
  end

  def labels_by_doc(dataset)
    dataset[:product_id].to_a.zip(dataset[:raw_label].to_a, dataset[:label].to_a).to_h { |doc, raw, label| [doc, [raw, label]] }
  end

  describe "the checks before labelling" do
    before { allow(context.logger).to receive(:warn) }

    it "raises the no-rows error for an empty store" do
      expect { described_class.call(context, Ltr::Data::RowStore.new, debug_mode: true) }
        .to raise_error(Ltr::InvalidDatasetError, /\AAggregation produced no rows: .*conversion_rate_targets.*dataset_builder\.query_id_field/)
    end

    it "warns once for a cascade action with no positive count" do
      finalize(real_rows.map { |row| row.merge(view_count: 0) })

      expect(context.logger).to have_received(:warn)
        .with("conversion_rate_targets['ctr']: no row has a positive view_count").once
      expect(context.logger).not_to have_received(:warn).with(/not found|defaulting/)
    end

    it "does not warn about a cascade action with a positive count in some row" do
      finalize(real_rows)

      expect(context.logger).not_to have_received(:warn).with(/no row has a positive/)
    end

    it "does not warn about impression_count" do
      finalize(real_rows.map { |row| row.merge(view_count: 0) })

      expect(context.logger).not_to have_received(:warn).with(/no row has a positive impression_count/)
    end
  end

  describe "the column order" do
    let(:min_documents_per_query) { 2 }
    let(:conversion_rate_targets) do
      [
        { "name" => "ctr", "numerator" => "view_count", "weight" => 1.0, "nu" => 10.0 },
        { "name" => "cvr", "numerator" => "purchase_count", "weight" => 1.0, "nu" => 10.0 },
      ]
    end
    let(:rows) do
      real_rows.map { |row| row.merge(purchase_count: 0, bm25_brand: 0.3, relevancy: 1.0).to_a.reverse.to_h }
    end

    it "puts the count columns in cascade_actions order after original_position" do
      expect(finalize(rows).keys.first(8))
        .to eq(%w[qid user_query product_id query_length_tokens original_position impression_count view_count purchase_count])
    end

    it "sorts the score columns by name" do
      expect(finalize(rows).keys.slice(8, 3)).to eq(%w[bm25_brand bm25_name relevancy])
    end

    it "puts bm25_fields_matched after the scores and before the finalizer's own columns" do
      expect(finalize(rows).keys.drop(11).first(2)).to eq(%w[bm25_fields_matched raw_label])
    end

    it "keeps impression_count after original_position in debug mode" do
      keys = finalize(rows).keys

      expect(keys.index("impression_count")).to eq(keys.index("original_position") + 1)
    end

    it "drops impression_count when debug mode is off" do
      dataset = described_class.call(context, Ltr::Data::RowStore.from_rows(rows.map(&:dup)))

      expect(dataset.keys).not_to include("impression_count")
    end

    it "raises when a fixed column is missing" do
      expect { finalize(rows.map { |row| row.except(:query_length_tokens) }) }
        .to raise_error(ArgumentError, /query_length_tokens/)
    end

    it "raises when impression_count is missing in debug mode" do
      expect { finalize(rows.map { |row| row.except(:impression_count) }) }
        .to raise_error(ArgumentError, /impression_count/)
    end
  end

  context "with supplied request features" do
    let(:feature_engineering) { %w[rank relative_score] }
    let(:min_documents_per_query) { 2 }

    it "preserves the supplied values and a missing value after finalization" do
      rows = real_rows.first(2).map.with_index do |row, index|
        row.merge(bm25_name_rank: [2, nil][index], bm25_name_relative_score: [0.4, nil][index])
      end
      dataset = finalize(rows)

      expect(dataset[:bm25_name_rank].to_a).to match([2, be_nan])
      expect(dataset[:bm25_name_relative_score].to_a).to match([0.4, be_nan])
    end

    context "with a transform on a supplied value" do
      let(:feature_transformations) { { "log1p" => ["bm25_name_relative_score"] } }

      before { allow(config).to receive(:all_features).and_return(["bm25_name_relative_score"]) }

      it "transforms the request value once" do
        rows = real_rows.first(2).map { |row| row.merge(bm25_name_relative_score: 0.4) }

        expect(finalize(rows)[:bm25_name_relative_score].to_a).to all(be_within(1e-9).of(Math.log(1.4)))
      end
    end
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
      { qid: 1, user_query: "boots", product_id: "e", query_length_tokens: 1, original_position: 1, impression_count: 1, view_count: 1, bm25_name: 0.3, bm25_fields_matched: 1 }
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
