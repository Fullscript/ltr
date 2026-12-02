# frozen_string_literal: true

# Turns the raw labels in each query into graded levels with k-means clustering.

class Ltr::DatasetAggregation::PerQueryKMeansLabelTransformer < Ltr::DatasetAggregation::PerQueryLabelTransformer
  DEFAULT_GROUPS = 5
  DEFAULT_OFFSET = 0
  MAX_ITERATIONS = 300
  RELATIVE_TOLERANCE = 1e-4
  MIN_BIN_WIDTH = 1e-8
  PAIRWISE_BLOCK_SIZE = 128

  # Returns `{ groups:, offset: }` from the `label_transformer` settings hash, or the defaults of 5 and 0.
  # Raises `Ltr::ConfigurationError` unless `groups` is an integer of at least 2 and `offset` is an integer of at least 0.
  def self.settings_from(label_transformer)
    {
      groups: setting(label_transformer, "groups", DEFAULT_GROUPS, "an integer of at least 2") { |value| value.is_a?(Integer) && value >= 2 },
      offset: setting(label_transformer, "offset", DEFAULT_OFFSET, "a non-negative integer") { |value| value.is_a?(Integer) && value >= 0 },
    }
  end

  private

    def query_labels(values)
      bins(values).map { |bin| bin + offset }
    end

    def offset
      settings[:offset]
    end

    def bins(values)
      distinct = values.uniq.sort
      if distinct.length <= groups
        ranks = distinct.each_with_index.to_h
        return values.map { |value| ranks[value] }
      end

      inner_edges = bin_edges(values, distinct.first, distinct.last)[1...-1]
      values.map { |value| inner_edges.bsearch_index { |edge| edge > value } || inner_edges.length }
    end

    def groups
      settings[:groups]
    end

    def bin_edges(values, min, max)
      centers = k_means_centers(values, min, max).sort
      edges = [min, *midpoints(centers), max]
      edges.each_with_index.select { |edge, index| index.zero? || edge - edges[index - 1] > MIN_BIN_WIDTH }.map(&:first)
    end

    def k_means_centers(values, min, max)
      mean = pairwise_sum(values) / values.length
      centred = values.map { |value| value - mean }
      tolerance = RELATIVE_TOLERANCE * (pairwise_sum(centred.map { |value| value * value }) / centred.length)
      centers = initial_centers(min, max).map { |center| center - mean }
      previous_assignments = nil

      MAX_ITERATIONS.times do
        assignments = assign(centred, centers)
        updated = update_centers(centred, assignments, centers)
        shift = pairwise_sum(centers.zip(updated).map { |old, new| (new - old)**2 })
        centers = updated
        break if assignments == previous_assignments || shift <= tolerance

        previous_assignments = assignments
      end

      centers.map { |center| center + mean }
    end

    # Copies numpy's pairwise summation so the labels match sklearn's KBinsDiscretizer bit for bit.
    def pairwise_sum(values, from = 0, count = values.length)
      if count < 8
        values[from, count].inject(-0.0, :+)
      elsif count <= PAIRWISE_BLOCK_SIZE
        partials = values[from, 8]
        unrolled = count - count % 8
        (8...unrolled).step(8) { |start| 8.times { |lane| partials[lane] += values[from + start + lane] } }
        total = ((partials[0] + partials[1]) + (partials[2] + partials[3])) + ((partials[4] + partials[5]) + (partials[6] + partials[7]))
        values[from + unrolled, count - unrolled].inject(total, :+)
      else
        half = count / 2
        half -= half % 8
        pairwise_sum(values, from, half) + pairwise_sum(values, from + half, count - half)
      end
    end

    def initial_centers(min, max)
      step = (max - min) / groups
      edges = (0..groups).map { |index| index * step + min }
      edges[-1] = max
      midpoints(edges)
    end

    def midpoints(values)
      values.each_cons(2).map { |low, high| (low + high) * 0.5 }
    end

    # Squared distance minus the value's own square, which is the same for every center.
    def assign(values, centers)
      values.map do |value|
        centers.each_index.min_by { |index| [centers[index] * centers[index] - 2 * value * centers[index], index] }
      end
    end

    def update_centers(values, assignments, centers)
      sums = Array.new(centers.length, 0.0)
      counts = Array.new(centers.length, 0)
      values.each_with_index do |value, index|
        sums[assignments[index]] += value
        counts[assignments[index]] += 1
      end

      reseed_empty_clusters!(values, assignments, centers, sums, counts)
      average_centers(sums, counts)
    end

    # Each empty cluster takes the value that sits farthest from its current center.
    def reseed_empty_clusters!(values, assignments, centers, sums, counts)
      empty = counts.each_index.select { |cluster| counts[cluster].zero? }
      return if empty.empty?

      farthest = values.each_index.max_by(empty.length) { |index| [(values[index] - centers[assignments[index]])**2, index] }
      empty.zip(farthest).each do |cluster, index|
        sums[assignments[index]] -= values[index]
        counts[assignments[index]] -= 1
        sums[cluster] = values[index]
        counts[cluster] = 1
      end
    end

    def average_centers(sums, counts)
      heaviest = counts.each_index.max_by { |cluster| [counts[cluster], -cluster] }
      sums.each_index do |cluster|
        sums[cluster] = counts[cluster].positive? ? sums[cluster] / counts[cluster] : sums[heaviest]
      end
      sums
    end
end
