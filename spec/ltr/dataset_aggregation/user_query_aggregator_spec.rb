# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::DatasetBuilder::UserQueryAggregator do
  let(:context) do
    Ltr::DatasetAggregation::DatasetBuilder::Context.new(
      instance_double(Ltr::ConfigLoader),
      query_id_field: "query_id",
      doc_id_field: "product_id",
      hit_ids_field: "query_response_hit_ids",
      split_ratios: Ltr::DatasetAggregation::DatasetBuilder::Context::DEFAULT_SPLIT_RATIOS,
      should_shuffle_data: false,
      random_seed: 123,
      additional_qid_fields: [],
      cascade_actions: %w[view],
      conversion_rate_targets: [],
      min_documents_per_query: 2,
      cascade_cutoff: false
    ).tap { |built| built.feature_names << :bm25_name }
  end

  def row(timestamp, impression_count:, bm25_name:, original_position:)
    { qid: 0, user_query: "shoes", product_id: "prodA", timestamp: timestamp, impression_count: impression_count,
      view_count: impression_count, bm25_name: bm25_name, original_position: original_position }
  end

  it "takes a document's scores from the latest session that examined it" do
    rows = [
      row(Time.utc(2025, 1, 1), impression_count: 1, bm25_name: 0.4, original_position: 2),
      row(Time.utc(2025, 1, 2), impression_count: 0, bm25_name: 1.9, original_position: 7),
    ]

    result = described_class.new(context).call(Ltr::Data::RowStore.from_rows(rows)).to_a

    expect(result).to eq([{ qid: 0, user_query: "shoes", product_id: "prodA", impression_count: 1, view_count: 1,
                            bm25_name: 0.4, original_position: 2 }])
  end

  it "takes the score from the session with a timestamp when impressions tie and the other has none" do
    rows = [
      row(nil, impression_count: 1, bm25_name: 0.4, original_position: 2),
      row(Time.utc(2025, 1, 1), impression_count: 1, bm25_name: 1.9, original_position: 7),
    ]

    result = described_class.new(context).call(Ltr::Data::RowStore.from_rows(rows)).to_a

    expect(result.first).to include(bm25_name: 1.9, original_position: 7)
  end

  it "falls back to the latest session for a document no session examined" do
    rows = [
      row(Time.utc(2025, 1, 1), impression_count: 0, bm25_name: 0.4, original_position: 5),
      row(Time.utc(2025, 1, 2), impression_count: 0, bm25_name: 1.9, original_position: 7),
    ]

    result = described_class.new(context).call(Ltr::Data::RowStore.from_rows(rows)).to_a

    expect(result.first).to include(impression_count: 0, bm25_name: 1.9, original_position: 7)
  end
end
