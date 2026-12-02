# frozen_string_literal: true

# Checks that each section of the loaded config has valid values.
# `validate!` runs when the config loads. `validate_aggregation!` runs when the UBI loaders start, because only aggregation needs those rules.

class Ltr::ConfigValidator
  AGGREGATION_ENGINES = %w[ruby sqlite].freeze

  # The keys the gem reads, by section. A nil value is a leaf or a hash the host fills with its own keys.
  KNOWN_KEYS = {
    "name" => nil,
    "seed" => nil,
    "model" => { "type" => nil, "name" => nil, "hyperparameters" => nil },
    "training" => { "nthread" => nil, "early_stopping_split" => nil, "modelling_dataset_path" => nil, "s3_region" => nil },
    "search_time_features" => nil,
    "optimized_features" => nil,
    "feature_engineering" => nil,
    "feature_store" => { "features" => nil, "include_in_deployment" => nil },
    "feature_transformations" => nil,
    "evaluation" => { "metrics" => nil, "split" => nil, "min_relevance_grade" => nil, "min_relevance_percentile" => nil },
    "optimization" => {
      "split" => nil, "metric_to_optimize" => nil, "complexity_penalty" => nil, "min_features" => nil,
      "feature_selection" => { "strategy" => nil }, "search_time_features" => nil, "feature_store_features" => nil,
      "iterations" => nil, "n_init" => nil, "hyperparameter_search_space" => nil,
      "bayesian_optimizer" => Ltr::Optimize::BayesianOptimizer::DEFAULT_CONFIG.keys.to_h { |key| [key.to_s, nil] }
    },
    "ubi_data_loader" => {
      "n_events" => nil, "max_days_ago" => nil, "batch_size" => nil,
      "custom_filters" => nil,
      "opensearch" => { "url" => nil, "username" => nil, "password" => nil },
      "index" => { "queries" => nil, "events" => nil }
    },
    "dataset_builder" => %w[
      aggregation_engine split_ratios query_id_field doc_id_field hit_ids_field additional_qid_fields
      should_shuffle_data min_documents_per_query label_quantiles cascade_cutoff negative_downsample_ratio
      debug_mode conversion_rate_targets conversion_features
    ].to_h { |key| [key, nil] },
    "dataset_aggregation" => { "staging_root" => nil, "sqlite" => { "cache_size_mb" => nil, "page_size" => nil } },
    "dataset_enricher" => { "class" => nil },
    "label_transformer" => { "class" => nil, "groups" => nil, "offset" => nil, "range" => nil },
    "deploy" => %w[
      enabled local local_path sagemaker_bucket execution_role instance_type instance_count image_uri metric minimum_metric_value
    ].to_h { |key| [key, nil] },
    "inference" => { "sagemaker" => { "open_timeout" => nil, "read_timeout" => nil } },
    "ssm" => ["enabled", *Ltr::Ssm::ParameterPaths::KEYS.values].to_h { |key| [key, nil] },
  }.freeze

  # Takes the merged config hash to check.
  def initialize(config)
    @config = config
  end

  # Checks each config section in turn. A section that is missing is skipped.
  # Raises `ConfigurationError` on the first invalid value.
  # Logs a warning for each key outside `KNOWN_KEYS`.
  def validate!
    warn_unknown_keys(config, known_keys, [])
    validate_seed!
    validate_model!
    validate_training!
    validate_dataset_builder!
    validate_dataset_aggregation!
    validate_label_transformer!
    validate_evaluation!
    validate_optimization!
    validate_deploy!
    validate_ssm!
  end

  # Checks the `dataset_builder` settings that only aggregation needs. `validate!` does not run these,
  # because a config used only to log events, train or deploy has no rate targets.
  # Raises `ConfigurationError` when `conversion_rate_targets` is missing or empty.
  # Raises it too when a `conversion_features` numerator or denominator is not a cascade action.
  # A cascade action is an action that a rate target names, or `impression`.
  # Raises it too when a cascade action's `<action>_count` column, or an `additional_qid_fields` entry,
  # is not a usable column name.
  def validate_aggregation!
    dataset_builder = config["dataset_builder"] || {}
    rate_targets = dataset_builder["conversion_rate_targets"]
    raise Ltr::ConfigurationError, "dataset_builder.conversion_rate_targets must be a non-empty array" unless rate_targets.is_a?(Array) && rate_targets.any?

    cascade_actions = Ltr::DatasetAggregation::CascadeActions.for(rate_targets)
    allowed_actions = cascade_actions + [Ltr::DatasetAggregation::CascadeActions.default_action]
    (dataset_builder["conversion_features"] || []).each { |feature| validate_feature_actions!(feature, allowed_actions, rate_targets) }
    validate_action_columns!(cascade_actions)
    validate_qid_fields!(dataset_builder["additional_qid_fields"], cascade_actions)
  end

  private

    attr_reader :config

    def known_keys
      return KNOWN_KEYS unless custom_label_transformer?

      KNOWN_KEYS.merge("label_transformer" => nil)
    end

    def custom_label_transformer?
      section = config["label_transformer"]
      transformer_class = section["class"] if section.is_a?(Hash)
      transformer_class.present? && !transformer_class.to_s.delete_prefix("::").start_with?("Ltr::DatasetAggregation::")
    end

    def warn_unknown_keys(section, known, path)
      section.each do |key, value|
        key_path = (path + [key]).join(".")
        if !known.key?(key)
          Ltr.config.logger.warn("Unknown config key `#{key_path}`. The gem ignores it. Check the spelling against docs/config.md.")
        elsif known[key].is_a?(Hash) && value.is_a?(Hash)
          warn_unknown_keys(value, known[key], path + [key])
        end
      end
    end

    def validate_seed!
      return unless config.key?("seed")

      seed = config["seed"]
      raise Ltr::ConfigurationError, "seed must be an integer (got #{seed.inspect})" unless seed.is_a?(Integer)
    end

    def validate_model!
      model = config["model"]
      return if model.nil?

      raise Ltr::ConfigurationError, "model.name is required" if model["name"].blank?

      hyperparameters = model["hyperparameters"]
      if hyperparameters && !hyperparameters.is_a?(Hash)
        raise Ltr::ConfigurationError, "model.hyperparameters must be a hash"
      end
    end

    def validate_training!
      training = config["training"]
      return if training.nil?

      path = training["modelling_dataset_path"]
      raise Ltr::ConfigurationError, "training.modelling_dataset_path is required" if path.blank?

      validate_split_role!("training.early_stopping_split", training["early_stopping_split"])
    end

    def validate_split_role!(key, split)
      return if split.nil?

      return if Ltr::Data::Splits::NAMES.include?(split.to_s)

      raise Ltr::ConfigurationError,
        "#{key} must be one of #{Ltr::Data::Splits::NAMES.join(", ")} (got #{split.inspect})"
    end

    def validate_dataset_builder!
      dataset_builder = config["dataset_builder"]
      return if dataset_builder.nil?

      validate_aggregation_engine!(dataset_builder["aggregation_engine"])
      validate_split_ratios!(dataset_builder["split_ratios"])
      validate_conversion_rate_targets!(dataset_builder["conversion_rate_targets"])
      validate_conversion_features!(dataset_builder)
      validate_min_documents_per_query!(dataset_builder["min_documents_per_query"])
      validate_debug_mode!(dataset_builder["debug_mode"])
      validate_negative_sampling!(dataset_builder["cascade_cutoff"], dataset_builder["negative_downsample_ratio"])
    end

    def validate_aggregation_engine!(engine)
      return if engine.nil?

      unless AGGREGATION_ENGINES.include?(engine)
        raise Ltr::ConfigurationError,
          "dataset_builder.aggregation_engine must be one of #{AGGREGATION_ENGINES.join(", ")} (got #{engine.inspect})"
      end
    end

    def validate_split_ratios!(split_ratios)
      return if split_ratios.nil?

      Ltr::Data::Splits.validate_ratios!(split_ratios)
    rescue ArgumentError => e
      raise Ltr::ConfigurationError, "dataset_builder.split_ratios #{e.message}"
    end

    def validate_conversion_features!(dataset_builder)
      query_id_field = dataset_builder["query_id_field"] || Ltr::ConfigLoader::DEFAULT_QUERY_ID_FIELD
      doc_id_field = dataset_builder["doc_id_field"] || Ltr::ConfigLoader::DEFAULT_DOC_ID_FIELD
      reserved_names = ["split", "label", query_id_field, doc_id_field]

      (dataset_builder["conversion_features"] || []).each do |feature|
        next unless reserved_names.include?(feature["name"])

        raise Ltr::ConfigurationError,
          "dataset_builder.conversion_features name '#{feature["name"]}' collides with a dataset column"
      end
    end

    # Raises when a rate target action has a `<action>_count` column that is not a usable name.
    # The bare action name is not checked, because it is only a string value in the events.
    def validate_action_columns!(cascade_actions)
      cascade_actions.each do |action|
        Ltr::DatasetAggregation::ColumnName.validate!("#{action}_count", "dataset_builder.conversion_rate_targets cascade action column")
      end
    end

    # Raises when `additional_qid_fields` is not an array of strings.
    # Raises when an entry is not a usable name, is listed twice, or equals the count column of a cascade action.
    def validate_qid_fields!(fields, cascade_actions)
      return if fields.nil?

      kind = "dataset_builder.additional_qid_fields"
      raise Ltr::ConfigurationError, "#{kind} must be an array of strings" unless fields.is_a?(Array) && fields.all?(String)

      count_columns = cascade_actions.to_h { |action| ["#{action}_count", action] }
      fields.each_with_index do |field, index|
        Ltr::DatasetAggregation::ColumnName.validate!(field, kind)
        raise Ltr::ConfigurationError, "#{kind} lists '#{field}' more than once" if fields.index(field) != index

        if count_columns.key?(field)
          raise Ltr::ConfigurationError,
            "#{kind} '#{field}' collides with the count column of the cascade action '#{count_columns[field]}'"
        end
      end
    end

    def validate_feature_actions!(feature, allowed_actions, rate_targets)
      %w[numerator denominator].each do |role|
        next if allowed_actions.include?(feature[role].to_s.delete_suffix("_count"))

        raise Ltr::ConfigurationError,
          "dataset_builder.conversion_features '#{feature["name"]}' #{role} '#{feature[role]}' is not a cascade action. " \
          "The actions that conversion_rate_targets names are #{allowed_actions.join(", ")} " \
          "(from #{rate_targets.map { |rate| rate["name"] }.join(", ")})"
      end
    end

    def validate_conversion_rate_targets!(rate_targets)
      return if rate_targets.nil?

      unless rate_targets.is_a?(Array) && rate_targets.any?
        raise Ltr::ConfigurationError, "dataset_builder.conversion_rate_targets must be a non-empty array when present"
      end

      rate_targets.each { |rate| validate_conversion_rate_target!(rate) }
    end

    def validate_conversion_rate_target!(rate)
      unless rate.is_a?(Hash)
        raise Ltr::ConfigurationError, "conversion_rate_targets entries must be hashes, got: #{rate.inspect}"
      end

      name = rate["name"]
      raise Ltr::ConfigurationError, "conversion_rate_targets entry is missing a name: #{rate.inspect}" if name.blank?

      raise_conversion_rate_error(name, "numerator is required") if rate["numerator"].blank?

      unless non_negative_number?(rate["weight"])
        raise_conversion_rate_error(name, "weight must be numeric and non-negative")
      end

      raise_conversion_rate_error(name, "nu must be greater than 0") unless positive_number?(rate["nu"])

      unless rate["denominator"].nil? || rate["denominator"].is_a?(String)
        raise_conversion_rate_error(name, "denominator must be a string when present")
      end

      unless rate["allow_invariant_violation"].nil? || boolean?(rate["allow_invariant_violation"])
        raise_conversion_rate_error(name, "allow_invariant_violation must be true or false when present")
      end
    end

    def raise_conversion_rate_error(name, problem)
      raise Ltr::ConfigurationError, "conversion_rate_targets['#{name}'].#{problem}"
    end

    def non_negative_number?(value)
      value.is_a?(Numeric) && value >= 0
    end

    def positive_number?(value)
      value.is_a?(Numeric) && value > 0
    end

    def boolean?(value)
      [true, false].include?(value)
    end

    def validate_min_documents_per_query!(min_documents_per_query)
      return if min_documents_per_query.nil?

      unless positive_integer?(min_documents_per_query)
        raise Ltr::ConfigurationError, "dataset_builder.min_documents_per_query must be a positive integer when present"
      end
    end

    def positive_integer?(value)
      value.is_a?(Integer) && value > 0
    end

    def validate_debug_mode!(debug_mode)
      return if debug_mode.nil?

      unless boolean?(debug_mode)
        raise Ltr::ConfigurationError, "dataset_builder.debug_mode must be true or false when present"
      end
    end

    def validate_negative_sampling!(cascade_cutoff, ratio)
      unless cascade_cutoff.nil? || boolean?(cascade_cutoff)
        raise Ltr::ConfigurationError, "dataset_builder.cascade_cutoff must be true or false when present"
      end
      return if ratio.nil?

      unless positive_number?(ratio)
        raise Ltr::ConfigurationError, "dataset_builder.negative_downsample_ratio must be a positive number when present"
      end

      unless cascade_cutoff == false
        raise Ltr::ConfigurationError,
          "dataset_builder.negative_downsample_ratio requires cascade_cutoff: false (with the cut-off on there are no negatives)"
      end
    end

    def validate_dataset_aggregation!
      dataset_aggregation = config["dataset_aggregation"]
      return if dataset_aggregation.nil?

      unless dataset_aggregation.is_a?(Hash)
        raise Ltr::ConfigurationError, "dataset_aggregation must be a hash"
      end

      validate_sqlite_settings!(dataset_aggregation["sqlite"])
    end

    def validate_sqlite_settings!(sqlite)
      return if sqlite.nil?

      raise Ltr::ConfigurationError, "dataset_aggregation.sqlite must be a hash" unless sqlite.is_a?(Hash)

      %w[cache_size_mb page_size].each do |key|
        value = sqlite[key]
        next if value.nil?

        unless positive_integer?(value)
          raise Ltr::ConfigurationError,
            "dataset_aggregation.sqlite.#{key} must be a positive integer when present"
        end
      end

      validate_page_size!(sqlite["page_size"])
    end

    def validate_page_size!(page_size)
      return if page_size.nil?

      valid = page_size.between?(512, 65_536) && (page_size & (page_size - 1)).zero?
      return if valid

      raise Ltr::ConfigurationError,
        "dataset_aggregation.sqlite.page_size must be a power of two between 512 and 65536 (got #{page_size})"
    end

    def validate_label_transformer!
      settings = config["label_transformer"]
      return if settings.nil?

      transformer = settings["class"]&.safe_constantize
      return unless transformer.is_a?(Class)

      if transformer < Ltr::DatasetAggregation::PerQueryLabelTransformer
        transformer.settings_from(settings)
      elsif transformer <= Ltr::DatasetAggregation::QuantileLabelTransformer
        transformer.label_quantiles_from(config["dataset_builder"] || {})
      end
    end

    def validate_evaluation!
      evaluation = config["evaluation"]
      return if evaluation.nil?

      metrics = evaluation["metrics"]
      raise Ltr::ConfigurationError, "evaluation.metrics must be a non-empty array" if metrics.blank?

      validate_split_role!("evaluation.split", evaluation["split"])
      validate_min_relevance!(evaluation)
    end

    def validate_min_relevance!(evaluation)
      percentile = evaluation["min_relevance_percentile"]
      return if percentile.nil?

      unless percentile.is_a?(Numeric) && percentile > 0 && percentile < 100
        raise Ltr::ConfigurationError,
          "evaluation.min_relevance_percentile must be numeric and between 0 and 100 exclusive (got #{percentile.inspect})"
      end
    end

    def validate_optimization!
      optimization = config["optimization"]
      return if optimization.nil?

      validate_split_role!("optimization.split", optimization["split"])
      Ltr::Optimize::FeatureSelection::Strategy.validate!(optimization.dig("feature_selection", "strategy"))
      metric = optimization["metric_to_optimize"]
      Ltr::Metrics::MetricScores.validate_spec!(metric, "optimization.metric_to_optimize") unless metric.nil?
      space = optimization["hyperparameter_search_space"]
      Ltr::Optimize::SearchSpace.validate!(space, "optimization.hyperparameter_search_space") unless space.nil?
      validate_bayesian_optimizer!(optimization)
    end

    def validate_bayesian_optimizer!(optimization)
      Ltr::Optimize::BayesianOptimizer.validate!(Ltr::Optimize::OptimizeHyperparameters.optimizer_options(optimization))
    end

    def validate_deploy!
      deploy = config["deploy"]
      return if deploy.nil?

      if deploy["local"] == true && deploy["local_path"].blank?
        raise Ltr::ConfigurationError, "deploy.local_path is required when deploy.local is true"
      end

      return unless deploy["enabled"] == true || deploy["local"] == true

      validate_sagemaker_settings!(deploy) if deploy["enabled"] == true
      validate_deploy_metric!(deploy)
    end

    def validate_sagemaker_settings!(deploy)
      %w[execution_role sagemaker_bucket].each do |key|
        raise Ltr::ConfigurationError, "deploy.#{key} is required when deploy.enabled is true" if deploy[key].blank?
      end

      image_uri = deploy["image_uri"]
      unless image_uri.nil? || image_uri.is_a?(String)
        raise Ltr::ConfigurationError, "deploy.image_uri must be a string (got #{image_uri.inspect})"
      end
    end

    def validate_deploy_metric!(deploy)
      metric = Ltr::Metrics::MetricScores.normalize_name(deploy["metric"])
      raise Ltr::ConfigurationError, "deploy.metric is required when deploy.enabled or deploy.local is true" if metric.blank?

      threshold = deploy["minimum_metric_value"]
      begin
        Float(threshold)
      rescue ArgumentError, TypeError
        raise Ltr::ConfigurationError,
          "deploy.minimum_metric_value must be numeric when deploy.enabled or deploy.local is true (got #{threshold.inspect})"
      end

      evaluation_metrics = config.dig("evaluation", "metrics")&.map { |name| Ltr::Metrics::MetricScores.normalize_name(name) } || []
      return if evaluation_metrics.empty?

      unless evaluation_metrics.include?(metric)
        raise Ltr::ConfigurationError,
          "deploy.metric '#{metric}' must be listed in evaluation.metrics (#{evaluation_metrics.join(", ")})"
      end
    end

    def validate_ssm!
      ssm = config["ssm"]
      return if ssm.nil?

      enabled = ssm["enabled"]
      unless [nil, true, false].include?(enabled)
        Ltr.config.logger.warn(
          "ssm.enabled is #{enabled.inspect}, not a boolean. Only the unquoted boolean true turns SSM on. SSM stays off."
        )
      end
      return unless enabled == true

      Ltr::Ssm::ParameterPaths::KEYS.each_value do |key|
        raise Ltr::ConfigurationError, "ssm.#{key} is required when ssm.enabled is true" if ssm[key].blank?
      end
    end
end
