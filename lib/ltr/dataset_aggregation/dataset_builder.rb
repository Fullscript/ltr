# frozen_string_literal: true

# Turns UBI queries and events into the labeled rows of the modelling dataset.

class Ltr::DatasetAggregation::DatasetBuilder
  extend Ltr::Callable

  def initialize(config, ubi_data, query_id_field: nil, doc_id_field: nil, should_shuffle_data: nil, debug_mode: nil)
    @config = config
    @ubi_data = ubi_data
    @context = Context.build(
      config,
      query_id_field: query_id_field,
      doc_id_field: doc_id_field,
      should_shuffle_data: should_shuffle_data,
      debug_mode: debug_mode
    )
  end

  # Joins and aggregates the UBI queries and events, then labels and splits them.
  # Empties the `ubi_data` hash it was given.
  # Raises `ArgumentError` if the UBI data, the ID fields or the conversion rate targets are invalid.
  # Returns the finished dataset as a `Rover::DataFrame`.
  def call
    validate_inputs!
    queries, events = extract_queries_and_events
    @ubi_data.clear
    logger.info("Initial data: #{queries.length} queries, #{events.length} events")

    queries_with_events = UbiJoiner.new(@context).call(queries, events)
    query_id_aggregated_data = QueryAggregator.new(@context).call(queries_with_events)
    queries_with_events.clear
    logger.info("Query ID aggregated data: #{query_id_aggregated_data.length} records")

    aggregated_data = UserQueryAggregator.new(@context).call(query_id_aggregated_data)
    query_id_aggregated_data.clear
    logger.info("User query aggregated data: #{aggregated_data.length} records")
    aggregated_data = NegativeDownsampler.new(@context).call(aggregated_data) if @context.negative_downsample_ratio

    Ltr::DatasetAggregation::DatasetFinalizer.call(@context, aggregated_data, debug_mode: @context.debug_mode)
  end

  # The feature transform steps that `call` applied to the dataset. Empty before `call`.
  def feature_transform_steps
    context.feature_transform_steps
  end

  # Doc id to feature name to value for each doc with no train rows, as `call` left them. Empty before `call`.
  def fallback_feature_totals
    context.fallback_feature_totals
  end

  # The names of the one-hot columns that `call` made. Empty before `call`.
  def one_hot_columns
    context.one_hot_columns
  end

  private

    attr_reader :ubi_data, :context

    def validate_inputs!
      raise ArgumentError, "UBI data must be a hash" unless ubi_data.is_a?(Hash)
      raise ArgumentError, "UBI data must contain :queries key" unless ubi_data.key?(:queries)
      raise ArgumentError, "UBI data must contain :events key" unless ubi_data.key?(:events)
      raise ArgumentError, "UBI queries cannot be empty" if ubi_data[:queries].blank?
      raise ArgumentError, "UBI events cannot be empty" if ubi_data[:events].blank?
      raise ArgumentError, "Query ID field must be a string" unless context.query_id_field.is_a?(String)
      raise ArgumentError, "Document ID field must be a string" unless context.doc_id_field.is_a?(String)
      unless context.conversion_rate_targets.is_a?(Array) && !context.conversion_rate_targets.empty?
        raise ArgumentError, "Conversion rate targets must be a non-empty array"
      end
    end

    def extract_queries_and_events
      [ubi_data[:queries], ubi_data[:events]]
    end

    def logger
      Ltr.config.logger
    end
end
