# frozen_string_literal: true

# Base class for adding features to the dataset.
# Subclasses fetch the features.

class Ltr::DatasetAggregation::DatasetEnricher
  extend Ltr::Callable

  NO_FEATURES_MESSAGE = "DatasetEnricher: No features found, returning original dataset"

  def initialize(dataset, config:)
    @dataset = dataset
    @config = config
  end

  # Looks up features for the unique doc IDs in the dataset and left-joins them on the `dataset_builder.doc_id_field` column.
  # Rows with no doc ID are ignored in the lookup.
  # A feature column becomes floats, and a nil is always NaN. A row with no doc ID keeps NaN features.
  # A missing value is nil, a Float NaN, a blank string or the string `"NaN"`.
  # A column is text when at least one non-missing value is a String. Each non-missing value becomes its `to_s`, and a missing value becomes nil.
  # A column of only blank and `"NaN"` strings becomes blank strings. In a column of numbers, a missing value becomes NaN.
  # The pipeline one-hot encodes the text columns afterwards.
  # When the features hold a doc ID more than once, it keeps the first row and logs a warning.
  # Doc IDs are strings. The features frame may hold Integer or String IDs, and both join as strings. A nil ID is skipped.
  # Raises `ArgumentError` unless the dataset is a `Rover::DataFrame` with that column.
  # Raises `ArgumentError` if an ID of the features frame is neither an Integer, a String nor nil, such as a Float.
  # Raises `ArgumentError` if a feature column has the name of a dataset column other than the `dataset_builder.doc_id_field` column.
  # Raises `Ltr::InvalidDatasetError` if the features frame has rows and none of their IDs are in the dataset.
  # Logs how many of the dataset doc IDs the features frame matched.
  # Returns the enriched dataset. Returns the dataset unchanged and logs `NO_FEATURES_MESSAGE` if it has no doc IDs or the features frame has no rows.
  # When it joins, the id column of the dataset is replaced in place by its IDs, with nil for a row that has none. The result keeps that column, so one missing id does not turn the others into floats.
  def call
    validate_dataset!
    doc_ids = normalized_doc_ids
    if doc_ids.compact.empty?
      logger.info(NO_FEATURES_MESSAGE)
      return dataset
    end

    features = fetch_features(doc_ids.compact.uniq)
    if features.size.zero?
      logger.info(NO_FEATURES_MESSAGE)
      return dataset
    end

    enrich_dataset_with_features(features, doc_ids)
  end

  # Receives the unique doc IDs of the dataset as they are in the dataset.
  # Subclasses must override it and return a `Rover::DataFrame` of features with a `dataset_builder.doc_id_field` column.
  def fetch_features(unique_doc_ids)
    raise NotImplementedError, "Subclasses must implement fetch_features method"
  end

  private

    attr_reader :dataset, :config

    def id_column
      config.doc_id_field
    end

    def validate_dataset!
      unless dataset.is_a?(Rover::DataFrame) && dataset.vectors.key?(id_column)
        raise ArgumentError, "Dataset must be a Rover::DataFrame with '#{id_column}' column. Got: #{dataset.class}"
      end
    end

    def normalized_doc_ids
      dataset[id_column].to_a.map { |id| missing_id?(id) ? nil : id }
    end

    def missing_id?(id)
      id.nil? || (id.respond_to?(:nan?) && id.nan?)
    end

    def enrich_dataset_with_features(features_df, doc_ids)
      clean_features = normalize_features_df(features_df)
      validate_ids_matched!(clean_features, doc_ids)
      validate_no_column_clash!(clean_features)

      doc_id_vector = Rover::Vector.new(doc_ids, type: :object)
      dataset[id_column] = doc_id_vector

      enriched = dataset.left_join(first_row_per_doc(clean_features), on: id_column)
      enriched[id_column] = doc_id_vector
      enriched
    end

    def validate_ids_matched!(features_df, doc_ids)
      dataset_ids = doc_ids.compact.uniq
      features_ids = features_df[id_column].to_a.compact.uniq
      matched = dataset_ids & features_ids
      if matched.empty?
        raise Ltr::InvalidDatasetError,
          "DatasetEnricher: none of the #{dataset_ids.size} doc ids in '#{id_column}' matched the #{features_ids.size} ids in the features frame. " \
          "Check that the host has the rows. " \
          "To run without the enricher, set `dataset_enricher.class` to blank."
      end

      logger.info("DatasetEnricher: matched #{matched.size} of #{dataset_ids.size} doc ids in '#{id_column}'")
    end

    def validate_no_column_clash!(features_df)
      clashing = (features_df.keys - [id_column]) & dataset.keys
      return if clashing.empty?

      raise ArgumentError, "Enricher features would overwrite dataset columns: #{clashing.join(", ")}"
    end

    def normalize_features_df(features_df)
      features_data = {}
      features_df.vectors.keys.each do |col|
        features_data[col] = if col == id_column
          string_ids(features_df[col].to_a)
        else
          normalized_values(features_df[col].to_a)
        end
      end

      Rover::DataFrame.new(features_data)
    end

    def normalized_values(values)
      present = values.reject { |v| missing_value?(v) }
      return text_values(values) if present.any?(String)
      return values.map { "" } if present.empty? && values.any? { |v| missing_marker?(v) }

      values.map { |v| missing_value?(v) ? Float::NAN : v.to_f }
    end

    def text_values(values)
      Rover::Vector.new(values.map { |v| missing_value?(v) ? nil : v.to_s }, type: :object)
    end

    def missing_value?(value)
      value.nil? || missing_marker?(value) || (value.is_a?(Float) && value.nan?)
    end

    def missing_marker?(value)
      value.is_a?(String) && (value.blank? || value == Ltr::Data::Csv::NAN_TOKEN)
    end

    def string_ids(ids)
      invalid_types = ids.compact.map(&:class).uniq - [Integer, String]
      unless invalid_types.empty?
        raise ArgumentError,
          "Enricher ids for column '#{id_column}' are #{invalid_types.join(", ")}. Cast the ids to Integer or String."
      end

      ids.map { |id| id&.to_s }
    end

    def first_row_per_doc(features_df)
      ids = features_df[id_column].to_a
      duplicated_ids = ids.tally.select { |_id, count| count > 1 }.keys
      return features_df if duplicated_ids.empty?

      seen = Set.new
      keep = ids.map { |id| !seen.add?(id).nil? }
      logger.warn("DatasetEnricher: #{keep.count(false)} duplicate #{id_column} row(s) in the features, keeping the first for each. Examples: #{duplicated_ids.first(5).join(", ")}")
      features_df[Rover::Vector.new(keep)]
    end

    def logger
      Ltr.config.logger
    end
end
