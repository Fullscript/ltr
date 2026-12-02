# frozen_string_literal: true

class Ltr::DatasetAggregation::DatasetBuilder
  # Holds the settings and shared helpers that the dataset builder steps read.
  class Context
    DEFAULT_SPLIT_RATIOS = {
      Ltr::Data::Splits::TRAIN => 0.7,
      Ltr::Data::Splits::VAL => 0.15,
      Ltr::Data::Splits::TEST => 0.15,
    }.freeze
    DEFAULT_MIN_DOCUMENTS_PER_QUERY = 3
    GEM_OWNED_COLUMNS = [:qid, :user_query, :timestamp, :original_position, :query_length_tokens, :bm25_fields_matched].freeze

    # Builds a context from the config.
    # A non-nil argument wins over the config.
    # Missing settings use the defaults.
    def self.build(config, query_id_field: nil, doc_id_field: nil,
      should_shuffle_data: nil, debug_mode: nil)
      dataset_builder = config.dataset_builder
      conversion_rate_targets = dataset_builder["conversion_rate_targets"] || []

      new(
        config,
        query_id_field: query_id_field || config.query_id_field,
        doc_id_field: doc_id_field || config.doc_id_field,
        hit_ids_field: config.hit_ids_field,
        split_ratios: resolve_split_ratios(dataset_builder),
        should_shuffle_data: should_shuffle_data.nil? ? (dataset_builder.dig("should_shuffle_data") != false) : should_shuffle_data,
        random_seed: config.seed,
        additional_qid_fields: dataset_builder["additional_qid_fields"] || [],
        conversion_rate_targets: conversion_rate_targets,
        cascade_actions: Ltr::DatasetAggregation::CascadeActions.for(conversion_rate_targets),
        min_documents_per_query: dataset_builder["min_documents_per_query"] || DEFAULT_MIN_DOCUMENTS_PER_QUERY,
        cascade_cutoff: dataset_builder.dig("cascade_cutoff") != false,
        negative_downsample_ratio: dataset_builder.dig("negative_downsample_ratio"),
        debug_mode: debug_mode.nil? ? config.debug_mode? : debug_mode
      )
    end

    # Returns the `split_ratios` from the config if it is set, or the defaults.
    def self.resolve_split_ratios(dataset_builder)
      configured = dataset_builder.dig("split_ratios")
      configured ? split_ratios_from_config(configured) : DEFAULT_SPLIT_RATIOS
    end

    # Returns the configured split ratios with string keys.
    # Raises `ArgumentError` if they fail `Ltr::Data::Splits.validate_ratios!`.
    def self.split_ratios_from_config(configured)
      ratios = configured.transform_keys(&:to_s)
      Ltr::Data::Splits.validate_ratios!(ratios)
      ratios
    end

    # The config that the context was built from.
    attr_reader :config

    # The name of the query ID field in UBI records. Defaults to `"query_id"`.
    attr_reader :query_id_field

    # The name of the document ID field in UBI event attributes. Defaults to `"doc_id"`.
    attr_reader :doc_id_field

    # The name of the field in a UBI query record that lists the hit document IDs.
    attr_reader :hit_ids_field

    # Hash of `"train"`, `"val"` and `"test"` to the share of unique queries in that split.
    attr_reader :split_ratios

    # Whether `SplitAssigner` shuffles the queries before it splits them. True unless set to false.
    attr_reader :should_shuffle_data

    # The top-level `seed`. It seeds the query shuffle and the negative downsampling. Defaults to 1967.
    attr_reader :random_seed

    # The query fields, besides `user_query`, that make two queries different. Empty by default.
    attr_reader :additional_qid_fields

    # The action names from the conversion rate targets, without the impression action.
    attr_reader :cascade_actions

    # The `conversion_rate_targets` list from the config, or an empty list.
    attr_reader :conversion_rate_targets

    # Queries with fewer rows than this are dropped by `DatasetFilters`. Defaults to 3.
    attr_reader :min_documents_per_query

    # Whether to drop documents ranked below the last one with a cascade action. True unless set to false.
    attr_reader :cascade_cutoff

    # Sets how many rows with no impressions each query keeps.
    # The cap is the query's rows with impressions times this number, rounded up.
    # Nil keeps every row.
    attr_reader :negative_downsample_ratio

    # Whether `DatasetFinalizer` skips the behavioural features. A dataset built this way is not fit for training.
    attr_reader :debug_mode

    # The names of the feature columns. Starts with `:original_position`, `:query_length_tokens` and `:bm25_fields_matched`.
    # `QueryAggregator` adds each feature name it sees.
    attr_accessor :feature_names

    # The group key of each `qid`: `user_query` and the `additional_qid_fields` values. `QueryAggregator` sets it.
    attr_reader :query_keys

    # The feature transform steps `DatasetFinalizer` applied. Empty until the finalizer runs.
    attr_accessor :feature_transform_steps

    # Doc id to feature name to value, for each doc with no train rows.
    # `BehaviouralFeatureBuilder` sums these over the val and test rows and `DatasetFinalizer` transforms them. Empty until then, and in `debug_mode`.
    attr_accessor :fallback_feature_totals

    # The names of the one-hot columns `FeatureEncoder` made. Empty until the encoder runs.
    attr_reader :one_hot_columns

    def initialize(config, query_id_field:, doc_id_field:, hit_ids_field:, split_ratios:, should_shuffle_data:,
      random_seed:, additional_qid_fields:, cascade_actions:,
      conversion_rate_targets:, min_documents_per_query:, cascade_cutoff: true, negative_downsample_ratio: nil, debug_mode: false)
      @config = config
      @query_id_field = query_id_field
      @doc_id_field = doc_id_field
      @hit_ids_field = hit_ids_field
      @split_ratios = split_ratios
      @should_shuffle_data = should_shuffle_data
      @random_seed = random_seed
      @additional_qid_fields = additional_qid_fields
      @cascade_actions = cascade_actions
      @conversion_rate_targets = conversion_rate_targets
      @min_documents_per_query = min_documents_per_query
      @cascade_cutoff = cascade_cutoff
      @negative_downsample_ratio = negative_downsample_ratio
      @debug_mode = debug_mode
      @feature_names = Set.new([:original_position, :query_length_tokens, :bm25_fields_matched])
      @feature_transform_steps = []
      @fallback_feature_totals = {}
      @one_hot_columns = []
      @query_keys = {}
    end

    # Returns `impression_count` and the `<action>_count` column of each cascade action.
    def count_columns
      @count_columns ||= Ltr::DatasetAggregation::CascadeActions.count_columns(cascade_actions)
    end

    # Returns the set of column names the gem writes into a document row, which a UBI score may not use.
    def reserved_feature_names
      @reserved_feature_names ||= (count_columns + GEM_OWNED_COLUMNS + [doc_id_field.to_sym]).to_set
    end

    # Returns true if a UBI score with this name would shadow a column the gem writes.
    def reserved_feature?(name)
      reserved_feature_names.include?(name.to_sym)
    end

    # Returns the logger from the gem config.
    def logger
      Ltr.config.logger
    end
  end
end
