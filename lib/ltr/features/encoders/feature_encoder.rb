# frozen_string_literal: true

# Replaces each string feature with one 0 or 1 column per value.

# Turns string features into 0 or 1 columns so XGBoost can read them.
class Ltr::Features::FeatureEncoder
  # Takes the context that supplies `doc_id_field`.
  def initialize(context)
    @context = context
  end

  # A column can be encoded if all its non-nil values are strings and at least one is not `"NaN"`.
  # Encoding adds one `<name>_<value>` column per distinct non-blank value.
  # Adds the new column names to `context.one_hot_columns`.
  # Skips `user_query`, the document ID column and `qid`.
  # Updates and returns the given `RowStore`.
  # Raises `Ltr::InvalidDatasetError` if a column mixes a string other than `"NaN"` with a non-string value other than nil.
  def call(aggregated_data)
    skipped = [:user_query, context.doc_id_field.to_sym, :qid]
    (aggregated_data.keys - skipped).each do |key|
      values = aggregated_data.pluck(key)
      encode_feature(aggregated_data, key, values) if string_column?(key, values)
    end
    aggregated_data
  end

  private

    attr_reader :context

    def string_column?(key, values)
      present = values.compact
      return false unless present.any? { |value| value.is_a?(String) && value != Ltr::Data::Csv::NAN_TOKEN }
      return true if present.all?(String)

      raise Ltr::InvalidDatasetError, "Column '#{key}' mixes text with other values, so it can't be one-hot encoded or read as a number"
    end

    def encode_feature(aggregated_data, feature_name, encoded_values)
      value_counts = count_feature_values(encoded_values)
      return aggregated_data if value_counts.empty?

      all_values = value_counts.keys
      aggregated_data.delete_column(feature_name)

      all_values.each do |value|
        encoded_feature_name = :"#{feature_name}_#{value}"
        context.one_hot_columns << encoded_feature_name.to_s
        aggregated_data.set_column(
          encoded_feature_name,
          encoded_values.map { |feature_value| (feature_value == value) ? 1 : 0 }
        )
      end
    end

    def count_feature_values(values)
      values.each_with_object(Hash.new(0)) do |value, counts|
        counts[value] += 1 if value.present?
      end
    end
end
