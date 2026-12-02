# frozen_string_literal: true

# Reads the modelling dataset from a local or S3 CSV file into a dataframe.

class Ltr::Data::Csv
  # The number of rows read first to decide whether each column is numeric or text.
  TYPE_SNIFF_ROWS = 500

  # The text that marks a missing value in the CSV.
  NAN_TOKEN = "NaN"

  class << self
    # Reads the modelling dataset CSV into a dataframe.
    # A path that starts with s3:// is read from S3, any other path from disk.
    # It adds .gz to the path and tries that file first, then the plain file.
    # Raises InvalidDatasetError when a local file or the header row is missing, or when a numeric column holds a non-numeric value.
    # `training.modelling_dataset_path` must be set.
    # The `doc_id_field` column always stays text, so ids such as "00123" keep their zeros.
    # A missing S3 object raises Aws::S3::Errors::NoSuchKey when the role can list the bucket. Otherwise the AWS error propagates.
    def read(config)
      dataset_path = config.modelling_dataset_path
      text_columns = [config.doc_id_field]

      if s3_storage?(dataset_path)
        logger.info("Reading CSV from S3: #{dataset_path}")
        read_from_s3(dataset_path, text_columns)
      else
        logger.info("Reading CSV locally: #{dataset_path}")
        read_locally(dataset_path, text_columns)
      end
    end

    # Turns the string "NaN" into Float::NAN in the object columns.
    # Changes the dataframe in place and returns it.
    def standardize_nans(df)
      df.keys.each do |column_name|
        column = df[column_name]
        next unless column.to_numo.is_a?(Numo::RObject)

        column.each_with_index do |value, index|
          column[index] = Float::NAN if nan?(value)
        end
      end

      df
    end

    private

      def s3_storage?(dataset_path)
        dataset_path.start_with?("s3://")
      end

      def read_from_s3(dataset_path, text_columns)
        s3_client = Ltr.config.s3_client
        s3_path = dataset_path.delete_prefix("s3://")
        s3_bucket, s3_key = s3_path.split("/", 2)

        fetched_key, body = fetch_s3_object_body(s3_client, s3_bucket, s3_key)
        read_from_stream(body, text_columns, compressed: fetched_key.end_with?(".gz"))
      end

      def fetch_s3_object_body(s3_client, bucket, key)
        compressed_key = "#{key}.gz"

        begin
          logger.info("Attempting to fetch compressed file: #{compressed_key}")
          response = s3_client.get_object(bucket: bucket, key: compressed_key)
          [compressed_key, response.body]
        rescue => error
          raise unless defined?(Aws::S3::Errors::NoSuchKey) && error.is_a?(Aws::S3::Errors::NoSuchKey)

          logger.info("Compressed file not found, falling back to: #{key}")
          response = s3_client.get_object(bucket: bucket, key: key)
          [key, response.body]
        end
      end

      def read_locally(dataset_path, text_columns)
        compressed_path = "#{dataset_path}.gz"

        if File.exist?(compressed_path)
          logger.info("Reading compressed file: #{compressed_path}")
          File.open(compressed_path, "rb") { |file| read_from_stream(file, text_columns, compressed: true) }
        elsif File.exist?(dataset_path)
          logger.info("Reading uncompressed file: #{dataset_path}")
          File.open(dataset_path, "rb") { |file| read_from_stream(file, text_columns, compressed: false) }
        else
          raise Ltr::InvalidDatasetError, "Dataset file not found: #{dataset_path}"
        end
      end

      def read_from_stream(io, text_columns, compressed:)
        if compressed
          logger.info("Decompressing gzip stream...")
          Zlib::GzipReader.wrap(io) { |gzip| parse(gzip, text_columns) }
        else
          parse(io, text_columns)
        end
      end

      def parse(io, text_columns)
        csv = ::CSV.new(io, skip_blanks: true)
        header = csv.shift
        raise Ltr::InvalidDatasetError, "Dataset has no header row" if header.nil?

        sniffed = []
        while sniffed.size < TYPE_SNIFF_ROWS && (record = csv.shift)
          sniffed << record
        end

        columns = TypedColumns.new(header, sniffed, text_columns: text_columns)
        csv.each { |record| columns.append(record) }

        columns.to_dataframe
      end

      def nan?(value)
        value == NAN_TOKEN
      end

      def logger
        Ltr.config.logger
      end
  end
end
