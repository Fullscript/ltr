# frozen_string_literal: true

# Uses the raw label as the final label with no change.

class Ltr::DatasetAggregation::IdentityLabelTransformer < Ltr::DatasetAggregation::LabelTransformer
  private

    def transform(aggregated_data)
      set_labels(aggregated_data, pluck_column(aggregated_data, :raw_label))
    end
end
