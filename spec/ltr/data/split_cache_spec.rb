# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Data::SplitCache do
  subject(:cache) { described_class.new(sample_df) }

  let(:sample_df) do
    Rover::DataFrame.new([
      { qid: 2, feature1: 1.1, feature2: 0.4, label: 0, split: "train" },
      { qid: 1, feature1: 0.5, feature2: 1.2, label: 0, split: "train" },
      { qid: 1, feature1: 0.7, feature2: 0.8, label: 1, split: "train" },
      { qid: 3, feature1: 0.9, feature2: 1.5, label: 1, split: "test" },
      { qid: 3, feature1: 1.0, feature2: 1.4, label: 0, split: "test" },
    ])
  end
  let(:features) { [:feature1, :feature2] }

  describe "#sorted" do
    it "returns the split sorted by qid" do
      expect(cache.sorted("train")[:qid].to_a).to eq([1, 1, 2])
      expect(cache.sorted("test")[:qid].to_a).to eq([3, 3])
    end

    it "sorts a split once however often it is asked for" do
      allow(Ltr::Data::Dataframe).to receive(:sorted_split).and_call_original

      3.times { cache.sorted("train") }

      expect(Ltr::Data::Dataframe).to have_received(:sorted_split).once
    end
  end

  describe "#groups" do
    it "returns the query group sizes of the sorted split" do
      expect(cache.groups("train")).to eq([2, 1])
      expect(cache.groups("test")).to eq([2])
    end

    it "computes the group sizes once however often they are asked for" do
      allow(Ltr::Data::Dataframe).to receive(:group_sizes).and_call_original

      3.times { cache.groups("test") }

      expect(Ltr::Data::Dataframe).to have_received(:group_sizes).once
    end
  end

  describe "#dmatrix" do
    it "builds a DMatrix over the requested features with the split's groups" do
      dmatrix = cache.dmatrix("train", features)

      expect(dmatrix.num_row).to eq(3)
      expect(dmatrix.num_col).to eq(2)
    end

    it "reuses the cached sort across feature sets" do
      allow(Ltr::Data::Dataframe).to receive(:sorted_split).and_call_original

      cache.dmatrix("train", features)
      cache.dmatrix("train", [:feature1])

      expect(Ltr::Data::Dataframe).to have_received(:sorted_split).once
    end
  end
end
