# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::SkippedQueries do
  let(:logger) { instance_double(Logger, warn: nil) }

  describe ".report_duplicates" do
    it "logs the duplicate count" do
      described_class.report_duplicates(logger, 3)

      expect(logger).to have_received(:warn)
        .with("Skipped 3 ubi_queries record(s) repeating an already-seen query_id; kept the newest record for each")
    end

    it "logs nothing for zero" do
      described_class.report_duplicates(logger, 0)

      expect(logger).not_to have_received(:warn)
    end
  end

  describe ".report_without_scores" do
    it "logs the no-scores count" do
      described_class.report_without_scores(logger, 2)

      expect(logger).to have_received(:warn).with("Skipped 2 ubi_queries record(s) with no `scores`")
    end

    it "logs nothing for zero" do
      described_class.report_without_scores(logger, 0)

      expect(logger).not_to have_received(:warn)
    end
  end
end
