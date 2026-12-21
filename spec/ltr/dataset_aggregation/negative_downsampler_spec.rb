# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::DatasetBuilder::NegativeDownsampler do
  def build_context(ratio, random_seed: 123, feature_engineering: [])
    context = Ltr::DatasetAggregation::DatasetBuilder::Context.new(
      instance_double(Ltr::ConfigLoader, feature_engineering: feature_engineering),
      query_id_field: "query_id",
      doc_id_field: "product_id",
      hit_ids_field: "query_response_hit_ids",
      split_ratios: Ltr::DatasetAggregation::DatasetBuilder::Context::DEFAULT_SPLIT_RATIOS,
      should_shuffle_data: false,
      random_seed: random_seed,
      additional_qid_fields: [],
      cascade_actions: %w[view],
      conversion_rate_targets: [],
      min_documents_per_query: 2,
      cascade_cutoff: false,
      negative_downsample_ratio: ratio
    )
    context.query_keys.merge!(0 => ["group 0"], 1 => ["group 1"])
    context
  end

  def rows(qid, positives:, negatives:)
    Array.new(positives) { |index| { qid: qid, product_id: "#{qid}-pos#{index}", impression_count: 1 } } +
      Array.new(negatives) { |index| { qid: qid, product_id: "#{qid}-neg#{index}", impression_count: 0 } }
  end

  def downsample(store_rows, ratio, **options)
    described_class.new(build_context(ratio, **options)).call(Ltr::Data::RowStore.from_rows(store_rows)).to_a
  end

  def negative_ids(result, qid)
    result.select { |row| row[:qid] == qid && row[:impression_count].zero? }.pluck(:product_id)
  end

  it "keeps ceil(ratio x positives) negatives per query group" do
    result = downsample(rows(0, positives: 3, negatives: 10) + rows(1, positives: 1, negatives: 10), 0.5)

    expect(negative_ids(result, 0).length).to eq(2)
    expect(negative_ids(result, 1).length).to eq(1)
  end

  it "keeps every negative when the group has fewer than the cap" do
    result = downsample(rows(0, positives: 2, negatives: 3), 2)

    expect(negative_ids(result, 0).length).to eq(3)
  end

  it "drops only enabled generated columns that have no values in the kept rows" do
    input = rows(0, positives: 1, negatives: 1)
    input.first.merge!(bm25_name_rank: -1)
    input.last.merge!(bm25_name_rank: 1, bm25_brand_rank: 1, bm25_brand_relative_score: 1.0, bm25_brand: 10)

    result = downsample(input, 0, feature_engineering: %w[rank])

    expect(result).to eq([input.first.merge(bm25_brand_relative_score: nil, bm25_brand: nil)])
  end

  it "never drops a positive" do
    input = rows(0, positives: 4, negatives: 20)

    expect(downsample(input, 1).reject { |row| row[:impression_count].zero? }).to eq(input.first(4))
  end

  it "keeps the surviving rows in their input order" do
    input = rows(0, positives: 2, negatives: 10)
    result = downsample(input, 1)

    expect(result).to eq(input.select { |row| result.include?(row) })
  end

  it "keeps the same negatives when the input order changes" do
    input = rows(0, positives: 2, negatives: 10)
    kept_ids = ->(store_rows) { downsample(store_rows, 1).pluck(:product_id).sort }

    expect(kept_ids.call(input.reverse)).to eq(kept_ids.call(input))
  end

  it "picks the same negatives for the same seed and others for another seed" do
    input = rows(0, positives: 1, negatives: 50)

    expect(negative_ids(downsample(input, 3), 0)).to eq(negative_ids(downsample(input, 3), 0))
    expect(negative_ids(downsample(input, 3, random_seed: 7), 0)).not_to eq(negative_ids(downsample(input, 3), 0))
  end
end
