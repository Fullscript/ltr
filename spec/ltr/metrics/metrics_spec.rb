# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Metrics::Metrics do
  describe ".ndcg_score" do
    it "returns 1.0 for perfect ranking" do
      ideal = [3, 2, 1]
      ranked = [3, 2, 1]
      expect(described_class.ndcg_score(ranked, ideal)).to eq(1.0)
    end

    it "returns expected ndcg for a known imperfect ranking" do
      ideal = [10, 0, 0, 1, 5]
      ranked = [0.1, 0.2, 0.3, 4, 70]
      expect(described_class.ndcg_score(ranked, ideal)).to be_within(0.0001).of(0.6956)
    end

    it "returns 0.0 if ideal DCG is zero" do
      ideal = [0, 0, 0]
      ranked = [0, 0, 0]
      expect(described_class.ndcg_score(ranked, ideal)).to eq(0.0)
    end

    it "uses all items when k is nil" do
      ideal = [1, 3, 2]
      ranked = [3, 2, 1]
      expect(described_class.ndcg_score(ranked, ideal, k: nil)).to be_within(0.0001).of(0.8174)
    end

    it "uses only top-k when k is given" do
      ideal = [1, 3, 2]
      ranked = [3, 2, 1]
      expect(described_class.ndcg_score(ranked, ideal, k: 2)).to be_within(0.0001).of(0.6787)
    end

    context "with exp_gain" do
      it "weights the top grades more heavily than linear gain does" do
        ideal = [10, 0, 0, 1, 5]
        ranked = [0.1, 0.2, 0.3, 4, 70]
        expect(described_class.ndcg_score(ranked, ideal, exp_gain: true)).to be_within(0.0001).of(0.4097)
      end

      it "uses all items when k is nil" do
        ideal = [1, 3, 2]
        ranked = [3, 2, 1]
        expect(described_class.ndcg_score(ranked, ideal, k: nil, exp_gain: true)).to be_within(0.0001).of(0.7364)
      end

      it "uses only top-k when k is given" do
        ideal = [1, 3, 2]
        ranked = [3, 2, 1]
        expect(described_class.ndcg_score(ranked, ideal, k: 2, exp_gain: true)).to be_within(0.0001).of(0.6091)
      end
    end

    context "when predictions tie" do
      it "scores a constant model the same whatever the row order" do
        expect(described_class.ndcg_score([0, 0, 0], [3, 0, 0])).to be_within(0.0001).of(0.7103)
        expect(described_class.ndcg_score([0, 0, 0], [0, 0, 3])).to be_within(0.0001).of(0.7103)
      end

      it "averages the gain over each tied group" do
        expect(described_class.ndcg_score([0.9, 0.5, 0.5], [0, 3, 1])).to be_within(0.0001).of(0.6230)
      end

      it "ties an Integer score with an equal Float score" do
        expect(described_class.ndcg_score([1, 1.0], [0, 3])).to be_within(0.0001).of(0.8155)
        expect(described_class.ndcg_score([1.0, 1], [0, 3])).to be_within(0.0001).of(0.8155)
      end

      it "averages the exponential gain, not the label, over a tied group" do
        expect(described_class.ndcg_score([0, 0, 0], [3, 0, 0], exp_gain: true)).to be_within(0.0001).of(0.7103)
      end

      it "counts only the tied positions inside the cutoff" do
        expect(described_class.ndcg_score([0, 0, 0], [3, 0, 0], k: 1)).to be_within(0.0001).of(1 / 3.0)
      end
    end

    it "raises when the ideal holds non-numeric relevance scores" do
      expect { described_class.ndcg_score([3, 2], ["high", "low"]) }
        .to raise_error(ArgumentError, "ideal must contain numeric relevance scores.")
    end

    it "raises error if k < 1" do
      expect { described_class.ndcg_score([3, 2], [1, 0], k: 0) }
        .to raise_error(ArgumentError, /k must be greater than 0/)
    end
  end

  describe ".dcg_score" do
    it "discounts each gain by log2 of its one-based position" do
      expect(described_class.dcg_score([3, 2, 1])).to be_within(0.0001).of(4.7619)
    end

    it "applies the 2^rel - 1 gain when exp_gain is set" do
      expect(described_class.dcg_score([3, 2, 1], exp_gain: true)).to be_within(0.0001).of(9.3928)
    end

    it "returns 0.0 for an empty ranking" do
      expect(described_class.dcg_score([], exp_gain: true)).to eq(0)
    end
  end

  describe ".map_score" do
    it "returns expected (min_relevance_grade: 1)" do
      ideal = [10, 0, 0, 1, 5]
      ranked = [0.1, 0.2, 0.3, 4, 70]
      expect(described_class.map_score(ranked, ideal, min_relevance_grade: 1)).to be_within(0.0001).of(0.8666)
    end

    it "returns expected (min_relevance_grade: 2)" do
      ideal = [10, 0, 0, 1, 5]
      ranked = [0.1, 0.2, 0.3, 4, 70]
      expect(described_class.map_score(ranked, ideal, min_relevance_grade: 2)).to be_within(0.0001).of(0.7)
    end

    it "uses all items when k is nil (min_relevance_grade: 2)" do
      ideal = [2, 2, 1, 1]
      ranked = [0, 1, 2, 3]
      expect(described_class.map_score(ranked, ideal, min_relevance_grade: 2, k: nil)).to be_within(0.0001).of(0.41666)
    end

    it "uses only top-k when k is given (min_relevance_grade: 2)" do
      ideal = [2, 2, 1, 1]
      ranked = [2, 0, 1, 3]
      expect(described_class.map_score(ranked, ideal, min_relevance_grade: 2, k: 2)).to be_within(0.0001).of(0.25)
    end

    it "returns 0.0 if no relevant in ideal (min_relevance_grade: 2)" do
      ideal = [1, 1]
      ranked = [0, 1]
      expect(described_class.map_score(ranked, ideal, min_relevance_grade: 2)).to eq(0.0)
    end

    it "raises error if k < 1" do
      ideal = [2, 2, 1, 1]
      ranked = [0, 1, 2, 3]
      expect {
        described_class.map_score(ranked, ideal, min_relevance_grade: 2, k: 0)
      }.to raise_error(ArgumentError, /k must be greater than 0/)
    end

    it "ignores a relevant item just past the cutoff" do
      expect(described_class.map_score([0.9, 0.8, 0.7], [0, 0, 1], k: 2)).to eq(0.0)
    end
  end

  describe ".mrr_score" do
    it "returns 1.0 when first item is relevant (min_relevance_grade: 1)" do
      ideal = [10, 0, 0, 1, 5]
      ranked = [0.1, 0.2, 0.3, 4, 70]
      expect(described_class.mrr_score(ranked, ideal, min_relevance_grade: 1)).to eq(1.0)
    end

    it "returns 0.2 when fifth item is relevant (min_relevance_grade: 10)" do
      ideal = [10, 0, 0, 1, 5]
      ranked = [0.1, 0.2, 0.3, 4, 70]
      expect(described_class.mrr_score(ranked, ideal, min_relevance_grade: 10)).to be_within(0.0001).of(0.2)
    end

    it "returns 0.0 when no relevant items exist (min_relevance_grade: 20)" do
      ideal = [10, 0, 0, 1, 5]
      ranked = [0.1, 0.2, 0.3, 4, 70]
      expect(described_class.mrr_score(ranked, ideal, min_relevance_grade: 20)).to eq(0.0)
    end

    it "uses only top-k when k is given (min_relevance_grade: 10, k: 2)" do
      ideal = [10, 0, 0, 1, 5]
      ranked = [0.1, 0.2, 0.3, 4, 70]
      expect(described_class.mrr_score(ranked, ideal, min_relevance_grade: 10, k: 2)).to eq(0)
    end

    it "raises error if k < 1" do
      ideal = [10, 0, 0, 1, 5]
      ranked = [0.1, 0.2, 0.3, 4, 70]
      expect {
        described_class.mrr_score(ranked, ideal, min_relevance_grade: 2, k: 0)
      }.to raise_error(ArgumentError, /k must be greater than 0/)
    end

    it "ignores a relevant item just past the cutoff" do
      expect(described_class.mrr_score([0.9, 0.8, 0.7], [0, 0, 1], k: 2)).to eq(0.0)
    end
  end

  describe ".precision_score" do
    it "returns 1.0 when all top-k are relevant (min_relevance_grade: 1, k: 2)" do
      ideal = [10, 0, 0, 1, 5]
      ranked = [0.1, 0.2, 0.3, 4, 70]
      expect(described_class.precision_score(ranked, ideal, min_relevance_grade: 1, k: 2)).to eq(1.0)
    end

    it "scores over every item when k is omitted" do
      expect(described_class.precision_score([0.9, 0.1], [1, 0])).to eq(0.5)
    end

    it "returns 0.0 for an empty group when k is omitted" do
      expect(described_class.precision_score([], [])).to eq(0.0)
    end

    it "returns 0.5 when 1 of top-2 is relevant (min_relevance_grade: 5, k: 2)" do
      ideal = [10, 0, 0, 1, 5]
      ranked = [0.1, 0.2, 0.3, 4, 70]
      expect(described_class.precision_score(ranked, ideal, min_relevance_grade: 5, k: 2)).to eq(0.5)
    end

    it "returns 0.0 when none of top-k are relevant (min_relevance_grade: 11, k: 3)" do
      ideal = [10, 0, 0, 1, 5]
      ranked = [0.1, 0.2, 0.3, 4, 70]
      expect(described_class.precision_score(ranked, ideal, min_relevance_grade: 11, k: 3)).to eq(0.0)
    end

    it "uses all items when k is nil (min_relevance_grade: 5)" do
      ideal = [10, 0, 0, 1, 5]
      ranked = [0.1, 0.2, 0.3, 4, 70]
      expect(described_class.precision_score(ranked, ideal, min_relevance_grade: 5, k: 5)).to eq(2.0 / 5)
    end

    it "uses only top-k when k is given (min_relevance_grade: 10, k: 1)" do
      ideal = [10, 0, 0, 1, 5]
      ranked = [0.1, 0.2, 0.3, 4, 70]
      expect(described_class.precision_score(ranked, ideal, min_relevance_grade: 10, k: 1)).to eq(0.0)
    end

    it "raises error if k < 1" do
      ideal = [10, 0, 0, 1, 5]
      ranked = [0.1, 0.2, 0.3, 4, 70]
      expect {
        described_class.precision_score(ranked, ideal, min_relevance_grade: 2, k: 0)
      }.to raise_error(ArgumentError, /k must be greater than 0/)
    end

    it "divides by k when the list is shorter than k" do
      expect(described_class.precision_score([0.9, 0.1], [1, 0], k: 5)).to eq(0.2)
    end
  end

  describe ".recall_score" do
    it "returns 1.0 when all relevant are retrieved (min_relevance_grade: 2)" do
      ideal = [2, 1, 2]
      ranked = [2, 1, 2]
      expect(described_class.recall_score(ranked, ideal, min_relevance_grade: 2)).to eq(1.0)
    end

    it "returns 0.0 when no relevant in ideal (min_relevance_grade: 3)" do
      ideal = [2, 2]
      ranked = [2, 2]
      expect(described_class.recall_score(ranked, ideal, min_relevance_grade: 3)).to eq(0.0)
    end

    it "returns 1 since all relevants are retrieved (min_relevance_grade: 2, k: nil)" do
      ideal = [2, 1, 2, 0]
      ranked = [1, 2, 3, 5]
      expect(described_class.recall_score(ranked, ideal, min_relevance_grade: 2)).to eq(1.0)
    end

    it "returns 0.5 since only 1 of 2 relevants are retrieved (min_relevance_grade: 2, k: 2)" do
      ideal = [2, 1, 2, 0]
      ranked = [1, 2, 3, 5]
      expect(described_class.recall_score(ranked, ideal, min_relevance_grade: 2, k: 2)).to eq(0.5)
    end

    it "raises error if k < 1" do
      ideal = [2, 1]
      ranked = [2, 2]
      expect {
        described_class.recall_score(ranked, ideal, min_relevance_grade: 2, k: 0)
      }.to raise_error(ArgumentError, /k must be greater than 0/)
    end

    it "ignores a relevant item just past the cutoff" do
      expect(described_class.recall_score([0.9, 0.8, 0.7], [0, 0, 1], k: 2)).to eq(0.0)
    end
  end

  describe ".descending_indices" do
    it "returns the positions of the predictions from highest to lowest" do
      expect(described_class.descending_indices([0.2, 0.9, 0.5])).to eq([1, 2, 0])
    end

    it "keeps tied predictions in their original order" do
      expect(described_class.descending_indices([0.5, 0.5, 0.9, 0.5])).to eq([2, 0, 1, 3])
    end
  end

  describe "a shared order" do
    let(:ranked) { [0.3, 0.9, 0.1, 0.5] }
    let(:ideal) { [1, 3, 0, 2] }
    let(:order) { described_class.descending_indices(ranked) }

    it "scores every metric exactly as computing the order per metric does" do
      expect(described_class.map_score(ranked, ideal, k: 3, order: order))
        .to eq(described_class.map_score(ranked, ideal, k: 3))
      expect(described_class.mrr_score(ranked, ideal, min_relevance_grade: 2, order: order))
        .to eq(described_class.mrr_score(ranked, ideal, min_relevance_grade: 2))
      expect(described_class.precision_score(ranked, ideal, k: 2, order: order))
        .to eq(described_class.precision_score(ranked, ideal, k: 2))
      expect(described_class.recall_score(ranked, ideal, k: 2, order: order))
        .to eq(described_class.recall_score(ranked, ideal, k: 2))
    end
  end

  describe ".relevant?" do
    it "returns true if label >= min relevance grade" do
      expect(described_class.relevant?(3, 2)).to be true
      expect(described_class.relevant?(2.1, 2)).to be true
      expect(described_class.relevant?(2, 2)).to be true
    end

    it "returns false if label < min relevance grade" do
      expect(described_class.relevant?(1, 2)).to be false
    end
  end

  describe ".relevance_threshold" do
    it "returns the percentile value as is when labels are not tied" do
      labels = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]

      expect(described_class.relevance_threshold(labels, 60)).to eq(6.0)
    end

    it "returns the next distinct value when the percentile lands on a tied value" do
      labels = ([0.5] * 7) + [0.8, 0.9, 1.0]

      expect(described_class.relevance_threshold(labels, 60)).to eq(0.8)
    end

    it "returns the single value when every label is identical" do
      expect(described_class.relevance_threshold([2.0] * 5, 60)).to eq(2.0)
    end

    it "raises when the percentile is 0" do
      expect {
        described_class.relevance_threshold([1, 2, 3], 0)
      }.to raise_error(ArgumentError, "percentile must be between 0 and 100 exclusive.")
    end

    it "raises when the percentile is 100" do
      expect {
        described_class.relevance_threshold([1, 2, 3], 100)
      }.to raise_error(ArgumentError, "percentile must be between 0 and 100 exclusive.")
    end

    it "raises when labels are empty" do
      expect {
        described_class.relevance_threshold([], 60)
      }.to raise_error(ArgumentError, "labels cannot be empty.")
    end

    it "returns the highest label when no value fits the requested share" do
      expect(described_class.relevance_threshold([1, 2, 3], 99.9)).to eq(3.0)
    end
  end
end
