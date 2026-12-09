# frozen_string_literal: true

# Creates the labels and applies the filters, encoding and feature steps to the aggregated rows.

class Ltr::DatasetAggregation::DatasetFinalizer
  extend Ltr::Callable

  def initialize(context, aggregated_data, debug_mode: false)
    @context = context
    @aggregated_data = aggregated_data
    @debug_mode = debug_mode
  end

  # Raises `Ltr::InvalidDatasetError` if `aggregated_data` has no rows.
  # Warns about each rate target column whose cascade action has a count of 0 in every row.
  # Puts the columns in one fixed order first, and raises `ArgumentError` if a column in that order is missing.
  # Creates the labels, then runs the filter, encoding, split and feature steps.
  # With `cascade_cutoff` off, rows with no impressions skip the labelling and get a label of 0.0.
  # With `debug_mode`, the behavioural features are skipped. Otherwise `impression_count` is dropped.
  # It leaves the feature transform steps it applied in `context.feature_transform_steps`, and the one-hot column names in `context.one_hot_columns`.
  # It also leaves the val and test totals of the documents with no train rows in `context.fallback_feature_totals`, with the same steps applied.
  # Returns the finished dataset as a `Rover::DataFrame` with a `split` column.
  def call
    raise_if_no_rows!
    warn_absent_cascade_actions
    order_columns(aggregated_data)
    examined_rows, negatives = split_negatives(aggregated_data)
    data = Ltr::DatasetAggregation::DatasetBuilder::LabelCreator.new(context).call(examined_rows)
    logger.info("Labels created for #{data.length} records")

    data = apply_label_transformer(data)
    data = append_negatives(data, negatives)
    data = Ltr::DatasetAggregation::DatasetBuilder::DatasetFilters.new(context).filter_queries_below_min_documents(data)
    data = Ltr::Features::FeatureEncoder.new(context).call(data)
    data = apply_feature_engineering(data)

    data = Ltr::DatasetAggregation::DatasetBuilder::SplitAssigner.new(context).call(data)
    data = add_behavioural_features(data)
    data = apply_feature_transformations(data)
    transform_fallback_feature_totals
    dataset = data.to_dataframe
    logger.info("Dataset building completed. Final dataset: #{dataset.length} rows, #{dataset.keys.length} columns")

    dataset
  end

  private

    attr_reader :context, :aggregated_data, :debug_mode

    def config
      context.config
    end

    def raise_if_no_rows!
      return unless aggregated_data.empty?

      raise Ltr::InvalidDatasetError,
        "Aggregation produced no rows: no cascade-action event matched a ranked, scored document of a loaded query record. " \
        "Check the conversion_rate_targets action names against the events index, dataset_builder.query_id_field and the date range."
    end

    # Both engines fill every count column with 0, so an action that never occurred has a column of zeros.
    def warn_absent_cascade_actions
      present_actions = context.cascade_actions.select do |action|
        aggregated_data.pluck(:"#{action}_count").any? { |count| count.to_i.positive? }
      end
      Ltr::DatasetAggregation::CascadeActions.absent_column_warnings(context.conversion_rate_targets, present_actions)
        .each { |message| logger.warn(message) }
    end

    # The order is the query and document columns, the count columns, the scores sorted by name, then `bm25_fields_matched`.
    def order_columns(data)
      columns = data.keys
      doc_id = context.doc_id_field.to_sym
      impressions = Ltr::DatasetAggregation::DatasetBuilder::LabelCreator::DEFAULT_DENOMINATOR
      counts = context.count_columns
      counts -= [impressions] unless debug_mode || columns.include?(impressions)
      leading_columns = [:qid, :user_query, doc_id, :query_length_tokens, :original_position, *counts]
      bm25_fields_matched = Ltr::DatasetAggregation::DerivedFeatures::BM25_FIELDS_MATCHED.to_sym
      scores = columns.difference(leading_columns, [bm25_fields_matched]).sort
      data.reorder_columns([*leading_columns, *scores, bm25_fields_matched])
    end

    # With the cascade cutoff on, the rows are already examined. Without it, zero-impression rows are set aside as negatives.
    def split_negatives(aggregated_data)
      return [aggregated_data, nil] if context.cascade_cutoff

      impressions = aggregated_data.pluck(Ltr::DatasetAggregation::DatasetBuilder::LabelCreator::DEFAULT_DENOMINATOR)
      negative_indices, examined_indices = (0...aggregated_data.length).partition { |index| impressions[index].to_i.zero? }
      [aggregated_data.select_indices(examined_indices), aggregated_data.select_indices(negative_indices)]
    end

    def apply_label_transformer(aggregated_data)
      transformer_class = Ltr::DatasetAggregation::LabelTransformer.resolve(config.label_transformer)
      logger.info("Applying label transformer: #{transformer_class}")
      transformer_class.call(aggregated_data, config: config)
    end

    def append_negatives(data, negatives)
      return data if negatives.nil? || negatives.empty?

      negatives.add_column(:raw_label, default: 0.0)
      negatives.add_column(:label, default: 0.0)
      logger.info("Appended #{negatives.length} label-0 negatives to #{data.length} labelled records")
      data.concat(negatives)
    end

    def apply_feature_engineering(aggregated_data)
      Ltr::Features::FeatureEngineering.engineer_features(aggregated_data, config)
    end

    def add_behavioural_features(data)
      if debug_mode
        warn_debug_mode_dataset
        return data
      end

      data = Ltr::DatasetAggregation::DatasetBuilder::BehaviouralFeatureBuilder.new(context).call(data)
      data.delete_column(Ltr::DatasetAggregation::DatasetBuilder::LabelCreator::DEFAULT_DENOMINATOR)
      context.fallback_feature_totals.each_value { |totals| totals.delete(Ltr::DatasetAggregation::DatasetBuilder::LabelCreator::DEFAULT_DENOMINATOR.to_s) }
      logger.info("Behavioural features calculated")
      data
    end

    def warn_debug_mode_dataset
      dropped = (config.dataset_builder["conversion_features"] || []).filter_map { |feature| feature["name"] }
      dropped_note = dropped.any? ? ", and conversion_features (#{dropped.join(", ")}) are absent entirely" : ""
      logger.warn("debug_mode enabled: this dataset is for analysis, NOT training. Skipping " \
        "BehaviouralFeatureBuilder means every *_count column (including impression_count) stays at its " \
        "per-(qid, doc) grain rather than the per-doc train-split total that inference serves (a doc with no train rows gets its val and test total instead)#{dropped_note}. " \
        "Training and feature optimization only warn about missing features and do not check how counts are grouped, so they will not catch this.")
    end

    def apply_feature_transformations(aggregated_data)
      transformer = Ltr::Features::FeatureTransformer.new(aggregated_data, config: config)
      transformed = transformer.call
      context.feature_transform_steps = transformer.steps
      transformed
    end

    def transform_fallback_feature_totals
      steps = context.feature_transform_steps
      context.fallback_feature_totals = context.fallback_feature_totals.transform_values do |totals|
        totals.to_h { |feature, value| [feature, Ltr::Features::TransformSteps.apply(steps, feature, value)] }
      end
    end

    def logger
      Ltr.config.logger
    end
end
