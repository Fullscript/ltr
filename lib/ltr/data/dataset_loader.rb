# frozen_string_literal: true

# Loads the modelling dataset and checks that it has the required columns.

# Loads and checks the modelling dataset.
class Ltr::Data::DatasetLoader
  REQUIRED_COLUMNS = [:qid, :label, :split].freeze

  class << self
    # Reads the dataset CSV with `Csv.read`, standardizes its NaN values and checks the required columns.
    # Raises what `Csv.read` raises, and InvalidDatasetError when a required column is missing.
    # Returns the dataset as a `Rover::DataFrame`.
    def load(config)
      df = Ltr::Data::Csv.read(config)
      df = Ltr::Data::Csv.standardize_nans(df)
      validate!(df)
      df
    end

    # Raises InvalidDatasetError that names the missing columns when the dataframe lacks `qid`, `label` or `split`.
    def validate!(df)
      missing_columns = REQUIRED_COLUMNS.reject { |column| df.include?(column) }
      return if missing_columns.empty?

      raise Ltr::InvalidDatasetError,
        "Missing required columns: #{missing_columns.join(", ")}. Required: #{REQUIRED_COLUMNS.join(", ")}"
    end
  end
end
