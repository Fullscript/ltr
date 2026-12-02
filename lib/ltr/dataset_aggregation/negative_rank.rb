# frozen_string_literal: true

# Ranks a negative row by a hash of the seed, the query group and the doc ID.
# Both aggregation engines call it, so they keep the same negatives for the same seed.

module Ltr::DatasetAggregation::NegativeRank
  class << self
    # Returns a signed 64-bit integer. The negatives with the lowest ranks are kept first.
    # `key_parts` are the group's values in a fixed order. Each one is compared as text, and nil stays nil.
    def for(seed, key_parts, doc_id)
      payload = JSON.generate([Integer(seed), *key_parts.map { |value| value&.to_s }, doc_id.to_s])
      Digest::SHA256.digest(payload).unpack1("q>")
    end
  end
end
