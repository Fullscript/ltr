# frozen_string_literal: true

# Runs the dataset aggregation with the chosen engine and saves the result.

class Ltr::DatasetAggregation::DatasetPipeline
  extend Ltr::Callable

  RUBY_ENGINE_NAME = "ruby"
  SQLITE_ENGINE_NAME = "sqlite"

  def initialize(config)
    @config = config
  end

  # Builds the dataset with the sqlite engine if `dataset_builder.aggregation_engine` is `sqlite`, and with the ruby engine otherwise.
  # Adds the enricher features if `dataset_enricher` is set, then saves the dataset.
  # Text columns from the enricher are one-hot encoded, and their flag names are added to the one-hot column names.
  # It also saves the feature transform steps, the one-hot column names and the fallback feature totals next to the dataset, in one `.serving.json` file.
  # Raises `Ltr::ConfigurationError` before any download if the enricher or the label transformer class does not exist.
  # Returns a `Ltr::PipelineResult`.
  def call
    logger.info("Starting dataset aggregation pipeline")
    enricher_class = resolve_enricher_class
    Ltr::DatasetAggregation::LabelTransformer.resolve(config.label_transformer)
    dataset, feature_transform_steps, one_hot_columns, fallback_feature_totals = (aggregation_engine == SQLITE_ENGINE_NAME) ? build_with_sqlite_engine : build_with_ruby_engine

    enriched_dataset, enriched_flag_names = enrich(dataset, enricher_class)

    logger.info("Saving dataset...")
    Ltr::Features::TransformStore.delete_dataset(config)
    Ltr::DatasetAggregation::DatasetSaver.call(config, enriched_dataset)
    Ltr::Features::TransformStore.write_dataset(config, feature_transform_steps, one_hot_columns + enriched_flag_names, fallback_feature_totals)
    logger.info("Dataset aggregation pipeline completed successfully")

    Ltr::PipelineResult.new(
      rows: enriched_dataset.length,
      columns: enriched_dataset.keys.length,
      enriched: !enricher_class.nil?,
      dataset_path: config.modelling_dataset_path
    )
  end

  private

    attr_reader :config

    def aggregation_engine
      config.dataset_builder.dig("aggregation_engine").presence || RUBY_ENGINE_NAME
    end

    def build_with_sqlite_engine
      logger.info("Aggregating UBI data with the sqlite engine")
      context = Ltr::DatasetAggregation::DatasetBuilder::Context.build(config)
      staging = Ltr::DatasetAggregation::SqliteStaging.new(context)
      phase = :download
      outer_error = $!

      begin
        Ltr::DatasetAggregation::SqliteUbiDataLoader.call(config, staging, context)

        phase = :aggregation
        read_sql = Ltr::DatasetAggregation::SqliteAggregator.call(config, staging, context)

        phase = :aggregate_load
        aggregated_data = Ltr::DatasetAggregation::AggregatedSqliteLoader.call(staging, read_sql, context)

        phase = :finalize
        dataset = Ltr::DatasetAggregation::DatasetFinalizer.call(context, aggregated_data, debug_mode: context.debug_mode)
        [dataset, context.feature_transform_steps, context.one_hot_columns, context.fallback_feature_totals]
      ensure
        # `$!` can still hold the host's error from its own rescue, so compare it with `outer_error`.
        staging.log_failure_diagnostics(phase, $!) if $! && !$!.equal?(outer_error)
        staging.cleanup!
      end
    end

    def build_with_ruby_engine
      logger.info("Loading UBI data...")
      ubi_data = Ltr::DatasetAggregation::UbiDataLoader.call(config)

      logger.info("Building dataset from UBI data...")
      builder = Ltr::DatasetAggregation::DatasetBuilder.new(config, ubi_data)
      dataset = builder.call
      [dataset, builder.feature_transform_steps, builder.one_hot_columns, builder.fallback_feature_totals]
    end

    def resolve_enricher_class
      class_name = config.dataset_enricher
      return nil if class_name.blank?

      class_name.constantize
    rescue NameError => error
      raise Ltr::ConfigurationError,
        "Invalid dataset_enricher class '#{class_name}': #{error.message}"
    end

    def enrich(dataset, enricher_class)
      if enricher_class.nil?
        logger.info("No dataset enricher configured, using original dataset")
        return [dataset, []]
      end

      logger.info("Applying dataset enricher: #{enricher_class}")
      base_columns = dataset.keys
      enriched_dataset = enricher_class.call(dataset, config:)
      logger.info("Dataset enrichment completed. Rows: #{enriched_dataset.length}")
      Ltr::Features::EnrichedColumnEncoder.call(enriched_dataset, base_columns:, doc_id_field: config.doc_id_field)
    end

    def logger
      Ltr.config.logger
    end
end
