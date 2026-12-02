# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Data::Dataframe do
  describe ".dmatrix_from_sorted" do
    let(:sorted_df) do
      Rover::DataFrame.new(qid: [1, 1], feature1: [0.1, 0.2], label: [0, 1])
    end

    ["[", "]", "<"].each do |character|
      it "raises ArgumentError naming the feature that has #{character.inspect}" do
        bad_name = "brand_a#{character}b"
        df = sorted_df.tap { |frame| frame[bad_name] = [1, 0] }

        expect { described_class.dmatrix_from_sorted(df, [:feature1, bad_name]) }
          .to raise_error(ArgumentError, /\[, \] or <.*#{Regexp.escape(bad_name)}/)
      end
    end

    it "names every bad feature and says a flag is `<column>_<value>`" do
      df = sorted_df.tap { |frame| frame["a[1"] = [1, 0] and frame["b<2"] = [0, 1] }

      expect { described_class.dmatrix_from_sorted(df, ["a[1", "b<2"]) }
        .to raise_error(ArgumentError, /a\[1, b<2.*`<column>_<value>`/)
    end

    it "builds a matrix for a normal name" do
      df = sorted_df.tap { |frame| frame["brand_acme-1.5"] = [1, 0] }

      expect(described_class.dmatrix_from_sorted(df, [:feature1, "brand_acme-1.5"]).num_row).to eq(2)
    end
  end

  describe ".dmatrix_from_dataframe" do
    let(:sample_df) do
      Rover::DataFrame.new([
        { qid: 1, feature1: 0.5, feature2: 1.2, label: 0, split: "train" },
        { qid: 1, feature1: 0.7, feature2: 0.8, label: 1, split: "train" },
        { qid: 2, feature1: 1.1, feature2: 0.4, label: 0, split: "train" },
        { qid: 3, feature1: 0.9, feature2: 1.5, label: 1, split: "test" },
        { qid: 3, feature1: 1.0, feature2: 1.4, label: 0, split: "test" },
      ])
    end
    let(:features) { [:feature1, :feature2] }
    let(:mock_dmatrix) { instance_double(XGBoost::DMatrix) }

    before do
      allow(XGBoost::DMatrix).to receive(:new).and_return(mock_dmatrix)
      allow(mock_dmatrix).to receive(:group=)
    end

    it "creates DMatrix for training split" do
      result = described_class.dmatrix_from_dataframe(sample_df, features, split: "train")

      expect(XGBoost::DMatrix).to have_received(:new).with(
        kind_of(Rover::DataFrame),
        label: kind_of(Object)
      )
      expect(mock_dmatrix).to have_received(:group=).with([2, 1])
      expect(result).to eq(mock_dmatrix)
    end

    it "creates DMatrix for test split" do
      result = described_class.dmatrix_from_dataframe(sample_df, features, split: "test")

      expect(XGBoost::DMatrix).to have_received(:new).with(
        kind_of(Rover::DataFrame),
        label: kind_of(Object)
      )
      expect(mock_dmatrix).to have_received(:group=).with([2])
      expect(result).to eq(mock_dmatrix)
    end

    it "sorts data by qid before creating DMatrix" do
      unsorted_df = Rover::DataFrame.new([
        { qid: 2, feature1: 1.1, feature2: 0.4, label: 0, split: "train" },
        { qid: 1, feature1: 0.5, feature2: 1.2, label: 0, split: "train" },
        { qid: 1, feature1: 0.7, feature2: 0.8, label: 1, split: "train" },
      ])

      described_class.dmatrix_from_dataframe(unsorted_df, features, split: "train")

      expect(mock_dmatrix).to have_received(:group=).with([2, 1])
    end
  end

  describe ".sorted_split" do
    let(:sample_df) do
      Rover::DataFrame.new([
        { qid: 2, feature1: 0.5, label: 0, split: "train" },
        { qid: 1, feature1: 0.7, label: 1, split: "train" },
        { qid: 3, feature1: 0.9, label: 1, split: "test" },
      ])
    end

    it "filters and sorts by qid using column indices" do
      result = described_class.sorted_split(sample_df, "train")

      expect(result[:qid].to_a).to eq([1, 2])
    end

    it "orders each query group by original_position" do
      df = Rover::DataFrame.new([
        { qid: 2, doc: "d", original_position: 1, split: "train" },
        { qid: 1, doc: "a", original_position: 13, split: "train" },
        { qid: 1, doc: "b", original_position: 5, split: "train" },
        { qid: 1, doc: "c", original_position: 9, split: "train" },
      ])

      result = described_class.sorted_split(df, "train")

      expect(result[:doc].to_a).to eq(%w[b c a d])
    end

    it "keeps file order for rows that share an original_position" do
      df = Rover::DataFrame.new([
        { qid: 1, doc: "a", original_position: 2, split: "train" },
        { qid: 1, doc: "b", original_position: 2, split: "train" },
        { qid: 1, doc: "c", original_position: 1, split: "train" },
      ])

      result = described_class.sorted_split(df, "train")

      expect(result[:doc].to_a).to eq(%w[c a b])
    end

    it "puts rows with no original_position after the positioned rows" do
      df = Rover::DataFrame.new([
        { qid: 1, doc: "a", original_position: nil, split: "train" },
        { qid: 1, doc: "b", original_position: 7, split: "train" },
        { qid: 1, doc: "c", original_position: 3, split: "train" },
      ])

      result = described_class.sorted_split(df, "train")

      expect(result[:doc].to_a).to eq(%w[c b a])
    end

    it "keeps file order within a query when the dataset has no original_position column" do
      df = Rover::DataFrame.new([
        { qid: 1, doc: "b", split: "train" },
        { qid: 1, doc: "a", split: "train" },
      ])

      result = described_class.sorted_split(df, "train")

      expect(result[:doc].to_a).to eq(%w[b a])
    end
  end

  describe ".sort_dataframe" do
    it "keeps rows with equal values in their original order" do
      docs = (0...30).map { |i| "doc#{i}" }
      df = Rover::DataFrame.new(qid: Array.new(30) { |i| i.even? ? 2 : 1 }, doc: docs)

      result = described_class.sort_dataframe(df, :qid)

      expected = docs.each_with_index.select { |_, i| i.odd? }.map(&:first) +
        docs.each_with_index.select { |_, i| i.even? }.map(&:first)
      expect(result[:doc].to_a).to eq(expected)
    end
  end

  describe ".group_by_qid" do
    it "groups predictions and labels by qid" do
      qids = [1, 1, 2, 2, 3]
      preds = [0.9, 0.8, 0.6, 0.7, 0.5]
      labels = [1, 0, 1, 1, 0]

      result = described_class.group_by_qid(qids, preds, labels)

      expect(result).to eq([
        [[0.9, 0.8], [1, 0]],
        [[0.6, 0.7], [1, 1]],
        [[0.5], [0]],
      ])
    end

    it "handles empty arrays" do
      result = described_class.group_by_qid([], [], [])

      expect(result).to eq([])
    end
  end

  describe ".group_sizes" do
    it "counts runs of equal adjacent qids, so a qid that reappears starts a new group" do
      expect(described_class.group_sizes([1, 1, 2, 1])).to eq([2, 1, 1])
    end
  end
end
