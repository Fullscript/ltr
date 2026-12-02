# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::DisplayPositions do
  def query(scores:, hit_ids: nil)
    record = { "query_attributes" => { "scores" => scores } }
    record["query_response_hit_ids"] = hit_ids unless hit_ids.nil?
    record
  end

  def positions(record) = described_class.for(record, hit_ids_field: "query_response_hit_ids", query_id_field: "query_id")

  let(:scores) { { "prodA" => { "ltr" => 0.1 }, "prodB" => { "ltr" => 0.9 }, "prodC" => { "ltr" => 0.5 } } }

  it "takes positions from query_response_hit_ids, not from the scores hash order" do
    expect(positions(query(scores: scores, hit_ids: %w[prodB prodC prodA])))
      .to eq("prodB" => 1, "prodC" => 2, "prodA" => 3)
  end

  it "reads the hit ids from the given field" do
    record = { "query_attributes" => { "scores" => scores }, "shown_ids" => %w[prodC prodA prodB] }

    expect(described_class.for(record, hit_ids_field: "shown_ids", query_id_field: "query_id")).to eq("prodA" => 2, "prodB" => 3, "prodC" => 1)
  end

  it "gives no position to a scored doc missing from query_response_hit_ids" do
    expect(positions(query(scores: scores, hit_ids: %w[prodB prodA]))).not_to have_key("prodC")
  end

  it "keeps the first occurrence of a doc listed twice" do
    expect(positions(query(scores: scores, hit_ids: %w[prodB prodA prodB]))["prodB"]).to eq(1)
  end

  it "matches numeric hit ids against string doc ids" do
    expect(positions(query(scores: { "42" => { "ltr" => 1 } }, hit_ids: [7, 42]))).to eq("42" => 2)
  end

  it "leaves a gap where a listed doc has no usable scores" do
    expect(positions(query(scores: scores.merge("prodB" => {}), hit_ids: %w[prodA prodB prodC])))
      .to eq("prodA" => 1, "prodC" => 3)
  end

  it "returns no positions for a record with no scores" do
    expect(positions({ "query_response_hit_ids" => %w[prodA] })).to eq({})
  end
end
