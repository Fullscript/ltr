# frozen_string_literal: true

# Base class for label transformers that work on one query at a time.

class Ltr::DatasetAggregation::PerQueryLabelTransformer < Ltr::DatasetAggregation::LabelTransformer
  # Returns an empty hash.
  # Subclasses override it to read their settings from the `label_transformer` settings hash and raise `Ltr::ConfigurationError` on a bad value.
  def self.settings_from(label_transformer)
    {}
  end

  def self.setting(label_transformer, key, default, requirement)
    value = label_transformer.fetch(key, default)
    return value if yield(value)

    raise Ltr::ConfigurationError, "label_transformer.#{key} must be #{requirement} (got #{value.inspect})"
  end
  private_class_method :setting

  private

    attr_reader :settings

    def validate!
      super
      raise ArgumentError, "Aggregated data must have a :qid column" unless qid_present?

      @settings = self.class.settings_from(config.label_transformer_settings)
    end

    def qid_present?
      aggregated_data.keys.include?(:qid)
    end

    def transform(aggregated_data)
      raw_labels = pluck_column(aggregated_data, :raw_label)
      qids = pluck_column(aggregated_data, :qid)
      labels = Array.new(raw_labels.length)

      raw_labels.each_index.group_by { |index| qids[index] }.each_value do |indices|
        query_labels(raw_labels.values_at(*indices).map(&:to_f)).each_with_index do |label, position|
          labels[indices[position]] = label
        end
      end

      set_labels(aggregated_data, labels)
    end

    def query_labels(values)
      raise NotImplementedError, "Subclasses must implement the query_labels method"
    end
end
