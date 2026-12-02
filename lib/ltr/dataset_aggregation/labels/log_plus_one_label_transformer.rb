# frozen_string_literal: true

# Sets each label to the natural log of the raw label plus one.

class Ltr::DatasetAggregation::LogPlusOneLabelTransformer < Ltr::DatasetAggregation::LabelTransformer
  private

    def transform(aggregated_data)
      labels = pluck_column(aggregated_data, :raw_label).map { |raw_label| apply_log_plus_one(raw_label) }
      set_labels(aggregated_data, labels)
    end

    def apply_log_plus_one(raw_label)
      return raw_label if raw_label.negative?

      Math.log(raw_label + 1)
    end
end
