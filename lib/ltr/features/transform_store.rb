# frozen_string_literal: true

# Saves and loads what serving needs from training and deploy: the feature transform steps, the one-hot column names and the feature store.
# The dataset file is one JSON file next to the modelling dataset with the steps and the names. It can also hold the fallback totals for documents with no train rows. The model file holds them as XGBoost attributes, and a local deploy can add the feature store.

module Ltr::Features::TransformStore
  DATASET_SUFFIX = ".serving.json"
  MODEL_ATTRIBUTE = :feature_transforms
  ONE_HOT_COLUMNS_ATTRIBUTE = :one_hot_columns
  FEATURE_STORE_ATTRIBUTE = :feature_store
  FALLBACK_FEATURE_TOTALS_KEY = :fallback_feature_totals

  class << self
    # Writes the steps and the one-hot column names next to the modelling dataset, locally or in S3. It replaces an old file.
    # The fallback totals (doc id to feature name to value) get their own key, and only when there are any.
    def write_dataset(config, steps, one_hot_columns, fallback_feature_totals = {})
      content = { MODEL_ATTRIBUTE => steps, ONE_HOT_COLUMNS_ATTRIBUTE => one_hot_columns }
      content[FALLBACK_FEATURE_TOTALS_KEY] = fallback_feature_totals if fallback_feature_totals.present?
      write_json(dataset_path(config), content)
    end

    # Reads the file saved next to the modelling dataset.
    # Raises `Ltr::ConfigurationError` if S3 returns `NoSuchKey` or the local file is missing.
    # S3 can return `AccessDenied` for a missing key without `s3:ListBucket`. That error passes through.
    def read_dataset(config)
      path = dataset_path(config)
      json = read_file(path)
      return JSON.parse(json) if json

      raise Ltr::ConfigurationError, "#{path} was not found. Run ltr:aggregate again."
    end

    def delete_dataset(config)
      delete_file(dataset_path(config))
    end

    # Stores the steps in the booster, so `save_model` writes them into the model file. An empty list replaces old steps.
    def write_model_steps(booster, steps)
      booster.set_attr(MODEL_ATTRIBUTE => JSON.generate(steps))
    end

    # Returns the steps stored in the booster, or an empty list for a model saved without them.
    def read_model_steps(booster)
      JSON.parse(booster.attr(MODEL_ATTRIBUTE) || "[]")
    end

    # Stores the one-hot column names in the booster, so `save_model` writes them into the model file. An empty list replaces old names.
    def write_model_one_hot_columns(booster, names)
      booster.set_attr(ONE_HOT_COLUMNS_ATTRIBUTE => JSON.generate(names))
    end

    # Returns the names stored in the booster, or an empty list for a model saved without them.
    def read_model_one_hot_columns(booster)
      JSON.parse(booster.attr(ONE_HOT_COLUMNS_ATTRIBUTE) || "[]")
    end

    # Stores the feature store (feature name to doc id to value) in the booster as compact JSON. A `nil` store deletes the attribute.
    def write_model_feature_store(booster, store)
      booster.set_attr(FEATURE_STORE_ATTRIBUTE => store && JSON.generate(store))
    end

    # Returns the feature store stored in the booster, or an empty hash for a model saved without one.
    def read_model_feature_store(booster)
      JSON.parse(booster.attr(FEATURE_STORE_ATTRIBUTE) || "{}")
    end

    # Stores the steps and the one-hot column names that the dataset was built with in the booster.
    # Pass the hash `read_dataset` returned as `dataset` to skip reading the file again.
    def write_model_attributes(booster, config, dataset = read_dataset(config))
      steps, one_hot_columns = dataset.fetch_values(MODEL_ATTRIBUTE.to_s, ONE_HOT_COLUMNS_ATTRIBUTE.to_s)
      write_model_steps(booster, steps)
      write_model_one_hot_columns(booster, one_hot_columns)
    end

    private

      def dataset_path(config)
        config.modelling_dataset_path.delete_suffix(".csv") + DATASET_SUFFIX
      end

      def write_json(path, value)
        json = JSON.generate(value)

        if path.start_with?("s3://")
          bucket, key = s3_location(path)
          Ltr.config.s3_client.put_object(bucket: bucket, key: key, body: json)
        else
          FileUtils.mkdir_p(File.dirname(path))
          File.write(path, json)
        end
      end

      def read_file(path)
        path.start_with?("s3://") ? read_s3(path) : read_local(path)
      end

      def delete_file(path)
        if path.start_with?("s3://")
          bucket, key = s3_location(path)
          Ltr.config.s3_client.delete_object(bucket: bucket, key: key)
        elsif File.exist?(path)
          File.delete(path)
        end
      end

      def read_s3(path)
        bucket, key = s3_location(path)
        Ltr.config.s3_client.get_object(bucket: bucket, key: key).body.read
      rescue => error
        raise unless defined?(Aws::S3::Errors::NoSuchKey) && error.is_a?(Aws::S3::Errors::NoSuchKey)

        nil
      end

      def read_local(path)
        File.exist?(path) ? File.read(path) : nil
      end

      def s3_location(path)
        path.delete_prefix("s3://").split("/", 2)
      end
  end
end
