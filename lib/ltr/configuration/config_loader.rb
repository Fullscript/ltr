# frozen_string_literal: true

# Loads the YAML config and merges an override file on top.
# Reads, validates and saves the config values.

class Ltr::ConfigLoader
  DEFAULT_SEED = 1967
  DEFAULT_QUERY_ID_FIELD = "query_id"
  DEFAULT_DOC_ID_FIELD = "doc_id"
  DEFAULT_HIT_IDS_FIELD = "query_response_hit_ids"

  # The merged config hash, with string keys.
  attr_reader :config
  # The base config file path as a `Pathname`. A relative path was resolved against `Ltr.config.root`.
  attr_reader :base_config_path
  # The override config file path as a `Pathname`, or nil when there is none.
  attr_reader :override_config_path

  # Loads the config at once with `reload!`. Raises `Ltr::ConfigurationError` when a config file is missing or cannot be loaded.
  def initialize(base_config_path:, override_config_path: nil, validate: true)
    @base_config_path = resolve_config_path(base_config_path)
    @override_config_path = resolve_config_path(override_config_path) if override_config_path
    @validate = validate

    reload!
  end

  # Returns the file that `save!` writes to. This is the override file when there is one, else the base file.
  def writable_config_path
    override_config_path || base_config_path
  end

  # Reads `name`. Returns nil when it is not set.
  def name
    config.dig("name")
  end

  # Reads the top-level `seed`.
  # It seeds the split shuffle, negative downsampling, the hyperparameter search and XGBoost.
  # Defaults to 1967, also when `seed` is nil.
  def seed
    config["seed"] || DEFAULT_SEED
  end

  # Reads `model.name`. Returns nil when it is not set.
  def model_name
    config.dig("model", "name")
  end

  # Reads `model.hyperparameters`. Returns an empty hash when the key is missing or blank.
  def hyperparameters
    config.dig("model", "hyperparameters") || {}
  end

  # Replaces `model.hyperparameters` in memory, with the keys converted to strings. The `model` section must already exist. Call `save!` to write it to disk.
  def hyperparameters=(new_hyperparameters)
    change(%w[model hyperparameters], new_hyperparameters&.transform_keys(&:to_s))
  end

  # True only when `deploy.local` is exactly true.
  def local_deploy_enabled?
    deploy["local"] == true
  end

  # Returns `deploy.local_path` as an absolute path string. A relative path resolves against `Ltr.config.root`. Returns nil when it is blank.
  def local_deploy_path
    path = deploy["local_path"]
    return nil if path.blank?

    resolve_config_path(path).to_s
  end

  # Returns every feature name the model can use.
  # When `optimized_features` is set, that list is returned as is.
  # Otherwise this joins the search time features, the derived features and the feature store features, without repeats.
  def all_features
    optimized_features || (search_time_features + derived_feature_names + feature_store_features).uniq
  end

  # Reads `optimized_features`, the exact list that `ltr:optimize` chose. Returns nil when the key is missing or the list is empty.
  def optimized_features
    config["optimized_features"].presence
  end

  # Replaces `optimized_features` in memory. Call `save!` to write it to disk.
  def optimized_features=(new_features)
    change(%w[optimized_features], new_features)
  end

  # Reads `feature_engineering`. Returns an empty array when the key is missing or blank.
  def feature_engineering
    config["feature_engineering"] || []
  end

  # Reads `search_time_features`. Returns an empty array when the key is missing or blank.
  def search_time_features
    config["search_time_features"] || []
  end

  # Replaces `search_time_features` in memory. Call `save!` to write it to disk.
  def search_time_features=(new_features)
    change(%w[search_time_features], new_features)
  end

  # Reads `feature_store.features`. Returns an empty array when the key is missing or blank.
  def feature_store_features
    config.dig("feature_store", "features") || []
  end

  # Replaces `feature_store.features` in memory. The `feature_store` section must already exist. Call `save!` to write it to disk.
  def feature_store_features=(new_features)
    change(%w[feature_store features], new_features)
  end

  # Reads the `evaluation` section. Returns an empty hash when the key is missing or blank.
  def evaluation
    config["evaluation"] || {}
  end

  # Reads `training.early_stopping_split`. Defaults to the test split.
  def early_stopping_split
    training["early_stopping_split"] || Ltr::Data::Splits::TEST
  end

  # Reads `evaluation.split`. Defaults to the test split.
  def evaluation_split
    evaluation["split"] || Ltr::Data::Splits::TEST
  end

  # Reads `optimization.split`. Defaults to the validation split.
  def optimization_split
    optimization["split"] || Ltr::Data::Splits::VAL
  end

  # Reads `training.modelling_dataset_path`. A relative local path resolves against `Ltr.config.root`, which is absolute once set, and comes back as an absolute path string.
  # An `s3://` URL and an absolute path stay as they are. Returns nil when it is not set.
  def modelling_dataset_path
    path = config.dig("training", "modelling_dataset_path")
    return path if path.blank? || path.start_with?("s3://")

    resolve_config_path(path).to_s
  end

  # Reads the `optimization` section. Returns an empty hash when the key is missing or blank.
  def optimization
    config["optimization"] || {}
  end

  # Reads `training.s3_region`. Returns nil when it is not set.
  def s3_region
    config.dig("training", "s3_region")
  end

  # Reads the `deploy` section. Returns an empty hash when the key is missing or blank.
  def deploy
    config["deploy"] || {}
  end

  # Reads `optimization.metric_to_optimize` in lowercase. Returns nil when it is not set.
  def metric_to_optimize
    metric = config.dig("optimization", "metric_to_optimize")
    metric && Ltr::Metrics::MetricScores.normalize_name(metric)
  end

  # Reads the `feature_store` section. Returns an empty hash when the key is missing or blank.
  def feature_store
    config["feature_store"] || {}
  end

  # Reads `ubi_data_loader.custom_filters`. Returns nil when it is not set.
  def custom_filters
    config.dig("ubi_data_loader", "custom_filters")
  end

  # Reads the `ubi_data_loader` section. Returns an empty hash when the key is missing or blank.
  def ubi_data_loader
    config["ubi_data_loader"] || {}
  end

  # Reads the `dataset_builder` section. Returns an empty hash when the key is missing or blank.
  def dataset_builder
    config["dataset_builder"] || {}
  end

  # True only when `dataset_builder.debug_mode` is exactly true.
  def debug_mode?
    dataset_builder.dig("debug_mode") == true
  end

  # Reads `dataset_builder.query_id_field`. Defaults to `query_id`.
  def query_id_field
    dataset_builder["query_id_field"] || DEFAULT_QUERY_ID_FIELD
  end

  # Reads `dataset_builder.doc_id_field`. Defaults to `doc_id`.
  def doc_id_field
    dataset_builder["doc_id_field"] || DEFAULT_DOC_ID_FIELD
  end

  # Reads `dataset_builder.hit_ids_field`. Defaults to `query_response_hit_ids`.
  def hit_ids_field
    dataset_builder["hit_ids_field"] || DEFAULT_HIT_IDS_FIELD
  end

  # Reads the `dataset_aggregation` section. Returns an empty hash when the key is missing or blank.
  def dataset_aggregation
    config["dataset_aggregation"] || {}
  end

  # Reads `dataset_enricher.class`, the enricher class name. Returns nil when it is not set.
  def dataset_enricher
    config.dig("dataset_enricher", "class")
  end

  # Reads `label_transformer.class`, the transformer class name. Returns nil when it is not set.
  def label_transformer
    config.dig("label_transformer", "class")
  end

  # Reads the whole `label_transformer` section. Returns an empty hash when the key is missing or blank.
  def label_transformer_settings
    config["label_transformer"] || {}
  end

  # Reads the `feature_transformations` section. Returns an empty hash when the key is missing or blank.
  def feature_transformations
    config["feature_transformations"] || {}
  end

  # Reads the `training` section. Returns an empty hash when the key is missing or blank.
  def training
    config["training"] || {}
  end

  # Reads `training.nthread`. Returns nil when it is not set.
  def nthread
    config.dig("training", "nthread")
  end

  # Reads the `ssm` section. Returns an empty hash when the key is missing or blank.
  def ssm
    config["ssm"] || {}
  end

  # True only when `ssm.enabled` is exactly true.
  def ssm_enabled?
    ssm&.dig("enabled") == true
  end

  # Reads the `inference` section. Returns an empty hash when the key is missing or blank.
  def inference
    config["inference"] || {}
  end

  # Reads the base config file and merges the override file on top. Hashes merge key by key. A nil override value keeps the base value. Any other override value replaces it.
  # Then it checks the feature engineering methods, and the config values unless validation is off. It logs a warning when SSM is off and `optimized_features` no longer matches `search_time_features` plus `feature_store.features`. Returns the merged config hash.
  # Raises `Ltr::ConfigurationError` when a file is missing or cannot be parsed, or a value is invalid. Raises ArgumentError for an unknown feature engineering method.
  # When it raises, the loader keeps its old config and its pending changes.
  def reload!
    base = load_yaml_file(@base_config_path)
    config = @override_config_path ? deep_merge(base, load_yaml_file(@override_config_path)) : base
    Ltr::Features::FeatureEngineering.validate_methods!(config["feature_engineering"])
    Ltr::ConfigValidator.new(config).validate! if @validate
    @changed_paths = []
    @config = config
    warn_when_optimized_features_stale
    @config
  end

  # Writes the keys set by the writers since the last `save!` into the text of `writable_config_path`, with `Ltr::Optimize::UpdateConfig`.
  # Other keys, ERB tags and comments outside the changed sections stay as they are. The file is not parsed. It does nothing when no key changed.
  def save!
    return if @changed_paths.empty?

    Ltr::Optimize::UpdateConfig.call(self, paths: @changed_paths)
    @changed_paths = []
  end

  private

    def change(keys, value)
      parent = keys[0...-1].reduce(config) { |hash, key| hash[key] }
      parent[keys.last] = value
      @changed_paths |= [keys]
    end

    def resolve_config_path(path)
      pathname = Pathname.new(path)
      return pathname if pathname.absolute?

      Ltr.config.root.join(path)
    end

    def load_yaml_file(path)
      # ERB runs before YAML parsing, so config files can use <%= %> tags.
      content = ERB.new(File.read(path)).result
      data = YAML.safe_load(content, aliases: true, permitted_classes: [Date, Time]) || {}
      raise Ltr::ConfigurationError, "the top level must be a mapping" unless data.is_a?(Hash)

      data
    rescue SyntaxError, StandardError => e
      raise Ltr::ConfigurationError, "Failed to load configuration from #{path}: #{e.message}"
    end

    def deep_merge(base, override)
      base.merge(override) do |_key, base_val, override_val|
        next base_val if override_val.nil?

        (base_val.is_a?(Hash) && override_val.is_a?(Hash)) ? deep_merge(base_val, override_val) : override_val
      end
    end

    def warn_when_optimized_features_stale
      return if optimized_features.nil? || ssm_enabled?
      return if optimized_features.sort == (search_time_features + feature_store_features).uniq.sort

      Ltr.config.logger.warn(
        "`optimized_features` does not match `search_time_features` plus `feature_store.features`. " \
        "Training uses `optimized_features`. Re-run `ltr:optimize`."
      )
    end

    def derived_feature_names
      Ltr::Features::FeatureEngineering.derived_feature_names(search_time_features, feature_engineering)
    end
end
