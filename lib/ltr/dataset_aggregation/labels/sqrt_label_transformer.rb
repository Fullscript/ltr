# frozen_string_literal: true

# Sets each label to the square root of the raw label.

class Ltr::DatasetAggregation::SqrtLabelTransformer < Ltr::DatasetAggregation::LabelTransformer
  private

    def transform(aggregated_data)
      labels = pluck_column(aggregated_data, :raw_label).map { |raw_label| apply_sqrt(raw_label) }
      set_labels(aggregated_data, labels)
    end

    def apply_sqrt(raw_label)
      return raw_label if raw_label.negative?

      Math.sqrt(raw_label)
    end
end
