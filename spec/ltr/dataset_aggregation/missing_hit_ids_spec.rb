# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::MissingHitIds do
  let(:logger) { instance_double(Logger, warn: nil) }

  def report(count, query_ids, kept:)
    described_class.report(logger, count, query_ids, kept: kept, hit_ids_field: "query_response_hit_ids")
  end

  it "warns with the count and the first 10 query ids when some records are skipped" do
    report(12, (0..11).map { |i| "q#{i}" }, kept: true)

    expect(logger).to have_received(:warn)
      .with("Skipped 12 ubi_queries record(s) with no query_response_hit_ids (first: q0, q1, q2, q3, q4, q5, q6, q7, q8, q9)")
  end

  it "stays silent when no record is skipped" do
    expect { report(0, [], kept: true) }.not_to raise_error

    expect(logger).not_to have_received(:warn)
  end

  it "warns, then raises with the hit_ids_field hint when every record is skipped" do
    expect { report(1, %w[q1], kept: false) }
      .to raise_error(ArgumentError, "No ubi_queries record has query_response_hit_ids. Check dataset_builder.hit_ids_field.")

    expect(logger).to have_received(:warn).with("Skipped 1 ubi_queries record(s) with no query_response_hit_ids (first: q1)")
  end
end
