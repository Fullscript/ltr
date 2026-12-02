# frozen_string_literal: true

# Scales the raw labels in each query to a configured range.

class Ltr::DatasetAggregation::PerQueryMinMaxLabelTransformer < Ltr::DatasetAggregation::PerQueryLabelTransformer
  DEFAULT_RANGE = [0, 1].freeze

  # Returns `{ range: [low, high] }` from the `label_transformer` settings hash, or `[0, 1]`.
  # Raises `Ltr::ConfigurationError` unless the range is two numbers with `0 <= low < high`.
  def self.settings_from(label_transformer)
    {
      range: setting(label_transformer, "range", DEFAULT_RANGE, "[low, high] with 0 <= low < high") do |value|
        value.is_a?(Array) && value.length == 2 && value.all?(Numeric) && value[0] >= 0 && value[0] < value[1]
      end,
    }
  end

  private

    def query_labels(values)
      low, high = settings[:range]
      min, max = values.minmax
      return Array.new(values.length, low.to_f) if max == min

      values.map { |value| low + (high - low) * (value - min) / (max - min) }
    end
end
