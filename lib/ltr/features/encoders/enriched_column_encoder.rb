# frozen_string_literal: true

# One-hot encodes the text columns an enricher added to the dataset.

class Ltr::Features::EnrichedColumnEncoder
  extend Ltr::Callable

  WARN_DISTINCT_VALUES = 10
  MAX_DISTINCT_VALUES = 100

  Context = Struct.new(:doc_id_field, :one_hot_columns)

  def initialize(dataset, base_columns:, doc_id_field:)
    @dataset = dataset
    @base_columns = base_columns
    @doc_id_field = doc_id_field
  end

  # Encodes each text column that is not in `base_columns` with `FeatureEncoder`, so the build columns such as `split` stay as they are.
  # Replaces each text column with one int 0 or 1 column per value, named `<column>_<value>`. A nil gives 0 in every flag.
  # Logs at info how many flags each text column becomes. Logs a warning when a column has `WARN_DISTINCT_VALUES` or more distinct values.
  # Updates the dataset in place and returns `[dataset, flag_names]`. The names are empty when there is no text column.
  # Raises `ArgumentError` if a text column has `MAX_DISTINCT_VALUES` or more distinct values, or if a flag has the name of a dataset column, or if two columns give the same flag name.
  def call
    text_columns = (dataset.keys - base_columns).select { |column| dataset[column].type == :object }
    return [dataset, []] if text_columns.empty?

    distinct_counts = distinct_value_counts(text_columns)
    validate_counts!(distinct_counts)
    log_flag_counts(distinct_counts)
    context = Context.new(doc_id_field, [])
    store = Ltr::Data::RowStore.from_rows(dataset[text_columns].to_a)
    Ltr::Features::FeatureEncoder.new(context).call(store)
    names = context.one_hot_columns
    validate_names!(names)

    text_columns.each { |column| dataset.delete(column) }
    names.each { |name| dataset[name] = Rover::Vector.new(store.pluck(name.to_sym), type: :int) }
    [dataset, names]
  end

  private

    attr_reader :dataset, :base_columns, :doc_id_field

    def distinct_value_counts(text_columns)
      text_columns.index_with { |column| dataset[column].to_a.reject(&:blank?).uniq.size }
    end

    def validate_counts!(distinct_counts)
      distinct_counts.each do |column, count|
        next if count < MAX_DISTINCT_VALUES

        raise ArgumentError,
          "Enricher text column '#{column}' has #{count} distinct values, which is #{MAX_DISTINCT_VALUES} or more. Drop the column or bucket its values into fewer categories."
      end
    end

    def log_flag_counts(distinct_counts)
      distinct_counts.each do |column, count|
        logger.warn("EnrichedColumnEncoder: column '#{column}' has #{count} distinct values and becomes #{count} flags. Consider bucketing its values into fewer categories.") if count >= WARN_DISTINCT_VALUES
        logger.info("EnrichedColumnEncoder: column '#{column}' becomes #{count} #{"flag".pluralize(count)}")
      end
    end

    def logger
      Ltr.config.logger
    end

    def validate_names!(names)
      duplicated = names.tally.select { |_name, count| count > 1 }.keys
      clashing = names & dataset.keys
      return if (duplicated + clashing).empty?

      raise ArgumentError, "Enricher text columns would give flag columns that already exist: #{(duplicated + clashing).uniq.join(", ")}"
    end
end
