# frozen_string_literal: true

# Reads the modelling dataset and returns the feature values for each document.

class Ltr::Deploy::FeatureExtractor
  extend Ltr::Callable

  def initialize(config, features)
    @config = config
    @features = features
    @dataset_path = config.modelling_dataset_path
    @doc_id_field = config.doc_id_field
  end

  # Returns a hash of doc id to a hash of feature values from the modelling dataset.
  # Nil, empty and `NaN` values are skipped. Numeric strings become floats and other strings stay strings.
  # A repeated doc id keeps its first row that has a usable value. A doc with no usable value is left out.
  # Raises `ArgumentError` for blank features or a missing `training.modelling_dataset_path`. Raises `RuntimeError` when the CSV lacks a needed column.
  def call
    validate_input!
    get_doc_features
  end

  private

    attr_reader :config, :features, :dataset_path, :doc_id_field

    def validate_input!
      raise ArgumentError, "Features cannot be empty" if features.blank?
      raise ArgumentError, "Missing modelling_dataset_path in config" unless dataset_path
    end

    def get_doc_features
      rows, headers = load_and_parse_csv
      return {} if rows.empty?

      validate_csv_headers!(headers, [doc_id_field] + features)

      rows.each_with_object({}) do |row, doc_features|
        doc_id = get_valid_doc_id(row)
        next if doc_id.nil? || doc_features.key?(doc_id)

        feature_values = extract_feature_values(row)
        doc_features[doc_id] = feature_values unless feature_values.empty?
      end
    end

    def load_and_parse_csv
      df = Ltr::Data::Csv.read(config)
      rows = df.to_a
      headers = df.keys
      [rows, headers]
    end

    def validate_csv_headers!(headers, required_columns)
      missing_columns = required_columns - headers
      raise "Missing required columns in CSV: #{missing_columns.join(", ")}" if missing_columns.any?
    end

    def get_valid_doc_id(row)
      doc_id_value = row[doc_id_field]
      return nil if doc_id_value.nil?

      doc_id = doc_id_value.to_s.strip
      return nil if doc_id.empty?

      doc_id
    end

    def extract_feature_values(row)
      feature_values = {}

      features.each do |feature_name|
        value_raw = row[feature_name]
        next if value_raw.nil?

        value_str = value_raw.to_s.strip
        next if value_str.empty? || value_str == "NaN"

        parsed_value = parse_value(value_str)
        feature_values[feature_name] = parsed_value unless parsed_value.nil?
      end

      feature_values
    end

    def parse_value(value_str)
      if value_str.match?(/\A-?\d*\.?\d+([eE][+-]?\d+)?\z/)
        value_str.to_f
      else
        value_str
      end
    end
end
