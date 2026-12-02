# frozen_string_literal: true

# Runs the aggregate, optimize or train pipeline by name with the config paths.

class Ltr::PipelineTask
  extend Ltr::Callable

  # The environment variable that holds the base config path.
  CONFIG_ENV_VAR = "LTR_CONFIG"

  # The pipeline class to run for each task name.
  PIPELINES = {
    aggregate: Ltr::DatasetAggregation::DatasetPipeline,
    optimize: Ltr::Optimize::OptimizePipeline,
    train: Ltr::Train::ModellingPipeline,
  }.freeze

  # `name` is `aggregate`, `optimize` or `train`. A blank path counts as not given.
  # Unless both paths are given, the `LTR_CONFIG` path is put first as the base config.
  # So when `LTR_CONFIG` is set, a single path is the override. When it is not set, a single path is the base.
  def initialize(name, base_config_path: nil, override_config_path: nil)
    @name = name.to_sym
    paths = [base_config_path.presence, override_config_path.presence].compact
    paths.unshift(ENV[CONFIG_ENV_VAR].presence) if paths.size < 2
    @base_config_path, @override_config_path = paths.compact
  end

  # Runs the named pipeline with a `ConfigLoader` built from the config paths, and logs a summary of its result.
  # Raises ArgumentError when the pipeline name is unknown or no config path is set.
  # Returns the `Ltr::PipelineResult` of the pipeline.
  def call
    pipeline = PIPELINES.fetch(name) do
      raise ArgumentError, "Unknown pipeline task '#{name}'. Available: #{PIPELINES.keys.join(", ")}"
    end
    if base_config_path.nil?
      raise ArgumentError, "ltr:#{name} needs a config path. Usage: rake \"ltr:#{name}[base_config,override_config]\" " \
        "or set #{CONFIG_ENV_VAR} (as the base; a single argument is then the override)"
    end

    log("base config: #{base_config_path}, override config: #{override_config_path || "none"}")
    result = pipeline.call(build_config)
    summary(result).each { |line| log(line) }
    result
  end

  private

    attr_reader :name, :base_config_path, :override_config_path

    def log(message)
      Ltr.config.logger.info("ltr:#{name} #{message}")
    end

    def build_config
      Ltr::ConfigLoader.new(base_config_path: base_config_path, override_config_path: override_config_path)
    end

    def summary(result)
      case name
      in :aggregate
        ["wrote #{result[:rows]} rows to #{result[:dataset_path]}"]
      in :optimize
        [
          "search_time_features: #{result[:features][:search_time_features].inspect}",
          "feature_store_features: #{result[:features][:feature_store_features].inspect}",
          "hyperparameters: #{result[:hyperparameters].inspect}",
        ]
      in :train
        [
          "metrics: #{result[:metrics].inspect}",
          "sagemaker deploy: #{describe_gate(result[:deployment])}",
          "local deploy: #{describe_gate(result[:local_deployment])}",
        ]
      end
    end

    def describe_gate(gate)
      details = gate.except(:deployed, :reason, :endpoint).map { |key, value| "#{key}=#{value}" }
      ["deployed=#{gate[:deployed]}", "reason=#{gate[:reason]}", *details].join(", ")
    end
end
