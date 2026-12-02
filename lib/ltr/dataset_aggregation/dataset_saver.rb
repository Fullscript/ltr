# frozen_string_literal: true

# Writes the finished dataset to a CSV file locally or in S3.

class Ltr::DatasetAggregation::DatasetSaver
  extend Ltr::Callable

  def initialize(config, dataset)
    @config = config
    @dataset = dataset
    @modelling_dataset_path = config.modelling_dataset_path
  end

  # Writes the dataset as gzipped CSV to the modelling dataset path with `.gz` added.
  # The path is in S3 if it starts with `s3://`, and a local file otherwise. Missing local directories are created.
  # Raises `ArgumentError` if the dataset is empty or not a `Rover::DataFrame`, or if the path does not end in `.csv`.
  def call
    validate_inputs!
    save_dataset
  end

  private

    def validate_inputs!
      raise ArgumentError, "Dataset is required" if @dataset.blank?
      raise ArgumentError, "Dataset must be a Rover::DataFrame" unless @dataset.is_a?(Rover::DataFrame)
      raise ArgumentError, "Modelling dataset path must end with .csv" if !@modelling_dataset_path.end_with?(".csv")
    end

    def save_dataset
      if s3_storage?
        logger.info("Saving dataset to S3...")
        save_dataset_to_s3
      else
        logger.info("Saving dataset locally...")
        save_dataset_locally
      end
    end

    def s3_storage?
      @is_s3_storage ||= @modelling_dataset_path.start_with?("s3://")
    end

    def save_dataset_to_s3
      s3_client = Ltr.config.s3_client
      s3_path = @modelling_dataset_path.delete_prefix("s3://")
      s3_bucket, s3_key = s3_path.split("/", 2)

      csv_data = @dataset.to_csv
      compressed_data = Zlib.gzip(csv_data)
      compressed_key = "#{s3_key}.gz"
      logger.info("Uploading to S3 bucket: #{s3_bucket}, key: #{compressed_key}")

      s3_client.put_object(
        bucket: s3_bucket,
        key: compressed_key,
        body: compressed_data
      )
      logger.info("S3 upload completed successfully")
    end

    def save_dataset_locally
      path = File.dirname(@modelling_dataset_path)
      filename = "#{File.basename(@modelling_dataset_path)}.gz"
      FileUtils.mkdir_p(path)

      csv_data = @dataset.to_csv
      compressed_data = Zlib.gzip(csv_data)

      full_path = File.join(path, filename)
      logger.info("Writing to file: #{full_path}")
      File.binwrite(full_path, compressed_data)
      logger.info("Local file saved successfully")
    end

    def logger
      Ltr.config.logger
    end
end
