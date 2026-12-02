# frozen_string_literal: true

# Base class for label transformers. It checks the data and sets the final label on each row.

class Ltr::DatasetAggregation::LabelTransformer
  extend Ltr::Callable

  IDENTITY_CLASS_NAME = "Ltr::DatasetAggregation::IdentityLabelTransformer"

  # Returns the class for the `label_transformer.class` name. A blank name gives `IdentityLabelTransformer`.
  # Raises `Ltr::ConfigurationError` if the name does not resolve.
  def self.resolve(class_name)
    class_name = IDENTITY_CLASS_NAME if class_name.blank?
    class_name.safe_constantize ||
      raise(Ltr::ConfigurationError, "Invalid label_transformer.class '#{class_name}': the class could not be found")
  end

  def initialize(aggregated_data, config:)
    @aggregated_data = aggregated_data
    @config = config
  end

  # Checks that the data is a non-empty `Ltr::Data::RowStore` with a `raw_label` column, then calls `transform`.
  # Raises `ArgumentError` if a check fails.
  # Subclasses define `transform`, which sets the final `label` and returns the data.
  def call
    validate!
    transform(aggregated_data)
  end

  private

    attr_reader :aggregated_data, :config

    def validate!
      raise ArgumentError, "Aggregated data must be a RowStore" unless aggregated_data.is_a?(Ltr::Data::RowStore)
      raise ArgumentError, "Aggregated data cannot be empty" if aggregated_data.empty?
      raise ArgumentError, "RowStore must have a :raw_label column" unless aggregated_data.keys.include?(:raw_label)
    end

    def transform(aggregated_data)
      raise NotImplementedError, "Subclasses must implement the transform method"
    end

    def pluck_column(data, key)
      data.pluck(key)
    end

    def set_labels(data, labels)
      data.set_column(:label, labels)
      data
    end

    def zero_labels(data)
      set_labels(data, Array.new(data.length, 0))
    end

    def logger
      Ltr.config.logger
    end
end
