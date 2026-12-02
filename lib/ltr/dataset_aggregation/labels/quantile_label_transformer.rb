# frozen_string_literal: true

# Turns the raw labels into graded levels with quantile thresholds of the positive labels.

class Ltr::DatasetAggregation::QuantileLabelTransformer < Ltr::DatasetAggregation::LabelTransformer
  DEFAULT_LABEL_QUANTILES = 10
  SAMPLES_PER_THRESHOLD = 10

  MIN_LABEL_QUANTILES = 3

  # Returns the `label_quantiles` setting from the `dataset_builder` settings hash, or the default when it is missing.
  # Raises `Ltr::ConfigurationError` when it is not an integer of at least 3.
  def self.label_quantiles_from(dataset_builder)
    value = dataset_builder["label_quantiles"]
    return DEFAULT_LABEL_QUANTILES if value.nil?
    return value if value.is_a?(Integer) && value >= MIN_LABEL_QUANTILES

    raise Ltr::ConfigurationError,
      "dataset_builder.label_quantiles must be an integer of at least #{MIN_LABEL_QUANTILES} (got #{value.inspect})"
  end

  private

    def transform(aggregated_data)
      positive_label_values = get_positive_label_values(aggregated_data)
      if positive_label_values.empty?
        zero_labels(aggregated_data)
        return aggregated_data
      end

      quantile_thresholds = get_quantile_thresholds(positive_label_values)
      logger.info("Quantile thresholds: #{quantile_thresholds}")

      apply_quantile_mapping(aggregated_data, quantile_thresholds)
    end

    def get_positive_label_values(data_with_labels)
      pluck_column(data_with_labels, :raw_label).select { |raw_label| raw_label.to_f > 0 }.sort
    end

    def get_quantile_thresholds(positive_label_values)
      target_quantiles = label_quantiles - 1
      max_unique_values = positive_label_values.uniq.length
      return positive_label_values.uniq.sort if target_quantiles >= max_unique_values

      sample_size = [target_quantiles * SAMPLES_PER_THRESHOLD, positive_label_values.length].min

      thresholds = (0...sample_size).map do |i|
        percentile = i * (100.0 / sample_size)
        index = ((percentile / 100.0) * positive_label_values.length).round
        positive_label_values[index]
      end.uniq

      step = (thresholds.length - 1).to_f / (target_quantiles - 1)
      (0...target_quantiles).map { |i| thresholds[(i * step).round] }
    end

    def label_quantiles
      @label_quantiles ||= self.class.label_quantiles_from(config.dataset_builder)
    end

    def apply_quantile_mapping(data_with_labels, quantile_thresholds)
      labels = pluck_column(data_with_labels, :raw_label).map do |raw_label|
        if raw_label.to_f <= 0
          0
        else
          quantile_thresholds.count { |threshold| raw_label >= threshold }
        end
      end

      set_labels(data_with_labels, labels)
    end
end
