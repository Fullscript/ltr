# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::PerQueryKMeansLabelTransformer do
  include_context "per_query_label_rows"

  let(:settings) { {} }
  let(:config) { instance_double(Ltr::ConfigLoader, label_transformer_settings: settings) }

  def labels_for(values, groups: nil)
    transformer_config = instance_double(Ltr::ConfigLoader, label_transformer_settings: groups ? { "groups" => groups } : {})
    described_class.call(rows_for(1 => values), config: transformer_config).pluck(:label)
  end

  describe ".call" do
    it "maps a query with five distinct values to 0 to 4 by value" do
      expect(labels_for([1.34, 1.23, 1.0, 0.3, 0.0])).to eq([4, 3, 2, 1, 0])
    end

    it "gives dense ranks when a query has fewer distinct values than groups" do
      expect(labels_for([0.9, 0.81, 0.9, 0.5])).to eq([2, 1, 2, 0])
    end

    it "labels a query with a single distinct value 0" do
      expect(labels_for([0.81, 0.81, 0.81])).to eq([0, 0, 0])
    end

    {
      "real query, all five bins used" => [5, [2.4352, 1.6147, 1.1769, 1.8219, 0.8885, 0.8109, 0.8109, 1.3961], [4, 2, 1, 3, 0, 0, 0, 1]],
      "real query, an empty cluster relocated" => [5, [4.2673, 0.6046, 1.5755, 0.7457, 0.8109, 0.8109, 0.9776], [4, 0, 3, 1, 1, 1, 2]],
      "real query, ten groups" => [
        10,
        [1.521, 1.1041, 0.4601, 0.7166, 0.7696, 0.5393, 1.2406, 0.784, 1.0985, 0.5383, 0.9776],
        [9, 7, 0, 2, 3, 1, 8, 4, 6, 1, 5],
      ],
      "a clump below one outlier" => [5, [0.8109] * 6 + [0.811, 0.8111, 0.8112, 0.8113, 5.0], [0, 0, 0, 0, 0, 0, 1, 1, 2, 3, 4]],
      "bins narrower than 1e-8 dropped" => [5, [0.0, 0.0, 0.0, 1e-9, 2e-9, 3e-9, 4e-9, 1.0], [0, 0, 0, 0, 0, 0, 0, 1]],
      "a cluster emptied by relocation takes the heaviest center" => [5, [0.705, 0.8478, 1.6698, 0.7883, 1.0485, 1.0662, 1.3444], [0, 1, 4, 1, 2, 2, 3]],
      "a relocation tie between min and max goes to the later point" => [5, [0.9079, 0.8109, 1.2898, 1.0836, 1.1997, 0.7457], [2, 1, 4, 3, 4, 0]],
      "a value on an edge goes to the upper bin" => [2, [0.0, 3.0, 4.0, 0.0, 2.0, 0.0], [0, 1, 1, 0, 1, 0]],
      "a mean that only numpy's pairwise sum reproduces" => [
        5,
        [0.9950352365155184, 0.751258180238462, 0.8161881915699263, 0.6447672423705046, 2.0770980694381738, 0.6447672423705046, 0.6911881915699263],
        [3, 1, 2, 0, 4, 0, 1],
      ],
    }.each do |description, (groups, values, expected)|
      it "matches scikit-learn's kmeans KBinsDiscretizer: #{description}" do
        expect(labels_for(values, groups: groups)).to eq(expected)
      end
    end

    {
      "a value midway between two centers goes to the lower cluster" => [2, [0.0, 4.0, 2.0], [0, 1, 0]],
      "an emptied cluster takes the lowest-numbered heaviest center" => [4, [4.0, 6.0, 3.0, 0.0, 5.0], [2, 3, 1, 0, 3]],
      "a run stopped by the shift tolerance before the assignments settle" => [
        5,
        [0.7, 1.6, 1.0, 6.8, 0.7, 0.8, 0.0, 0.3, 0.4, 0.3, 2.2, 5.1, 2.2, 1.9],
        [1, 2, 1, 4, 1, 1, 0, 0, 1, 0, 2, 3, 2, 2],
      ],
    }.each do |description, (groups, values, expected)|
      it "pins a k-means edge case: #{description}" do
        expect(labels_for(values, groups: groups)).to eq(expected)
      end
    end

    it "labels a query of more than 128 docs by its five clusters" do
      values = Array.new(200) { |index| (index % 5) + (index / 5) * 0.001 }

      expect(labels_for(values)).to eq(Array.new(200) { |index| index % 5 })
    end

    context "with an offset" do
      let(:settings) { { "offset" => 1 } }

      it "shifts every label by the offset" do
        labels = described_class.call(rows_for(1 => [1.34, 1.23, 1.0, 0.3, 0.0], 2 => [0.81, 0.81]), config: config).pluck(:label)

        expect(labels).to eq([5, 4, 3, 2, 1, 1, 1])
      end
    end

    it "keeps labels ordered by raw label and equal for equal raw labels" do
      values = Array.new(80) { |index| (index % 4).zero? ? 0.81 : ((index * 37) % 23) * 0.05 }
      labels = labels_for(values)

      values.each_index.to_a.combination(2).each do |a, b|
        expect(labels[a]).to eq(labels[b]) if values[a] == values[b]
        expect(labels[a]).to be >= labels[b] if values[a] > values[b]
      end
    end

    it "bins each query independently of the others" do
      first_query = [2.4352, 1.6147, 1.1769, 1.8219, 0.8885, 0.8109, 0.8109, 1.3961]
      alone = described_class.call(rows_for(1 => first_query), config: config).pluck(:label)
      with_wide_query = described_class.call(rows_for(1 => first_query, 2 => [0.0, 50.0, 100.0, 7.5, 3.2, 0.1]), config: config)
      with_other_values = described_class.call(rows_for(1 => first_query, 2 => [0.81, 0.82, 0.83, 0.84, 0.85, 0.86]), config: config)

      expect(with_wide_query.to_a.select { |row| row[:qid] == 1 }.pluck(:label)).to eq(alone)
      expect(with_other_values.to_a.select { |row| row[:qid] == 1 }.pluck(:label)).to eq(alone)
    end

    it "writes integer labels" do
      rows = rows_for(1 => [1.34, 1.23, 1.0, 0.3, 0.0, 0.7])
      result = described_class.call(rows, config: config)

      expect(result.pluck(:label)).to all(be_an(Integer))
    end

    [1, 0, 2.5, "5"].each do |groups|
      context "with groups #{groups.inspect}" do
        let(:settings) { { "groups" => groups } }

        it "raises a configuration error" do
          expect {
            described_class.call(rows_for(1 => [1.0, 2.0]), config: config)
          }.to raise_error(Ltr::ConfigurationError, /label_transformer.groups must be an integer of at least 2/)
        end
      end
    end

    [-1, 1.5, "1"].each do |offset|
      context "with offset #{offset.inspect}" do
        let(:settings) { { "offset" => offset } }

        it "raises a configuration error" do
          expect {
            described_class.call(rows_for(1 => [1.0, 2.0]), config: config)
          }.to raise_error(Ltr::ConfigurationError, /label_transformer.offset must be a non-negative integer/)
        end
      end
    end
  end
end
