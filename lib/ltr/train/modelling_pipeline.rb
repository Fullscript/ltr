# frozen_string_literal: true

# Runs training, evaluation and deployment from the config.

class Ltr::Train::ModellingPipeline
  extend Ltr::Callable

  def initialize(config)
    @config = config
  end

  # Loads the dataset, trains and evaluates the model, then runs the deploy gate and the local deploy.
  # Both deploys use the same `deploy.minimum_metric_value`, but each checks it on its own.
  # Returns a `Ltr::PipelineResult` with the metrics, the optimization split metrics and both deploy results.
  def call
    logger.info("Starting modelling pipeline")

    logger.info("Loading dataset...")
    df = Ltr::Data::DatasetLoader.load(config)

    logger.info("Training XGBoost model...")
    booster = Ltr::Train::XgbTrainer.call(config, df: df)

    metrics, optimization_split_metrics = evaluate(df, booster)

    logger.info("Checking deployment eligibility...")
    deployment = Ltr::Train::DeployGate.call(config, booster, metrics)
    local_deployment = deploy_locally_if_configured(booster, metrics)
    logger.info("Modelling pipeline completed successfully")

    Ltr::PipelineResult.new(
      metrics: metrics,
      optimization_split_metrics: optimization_split_metrics,
      deployed: deployment[:deployed],
      deployment: deployment,
      local_deployment: local_deployment
    )
  end

  private

    attr_reader :config

    def evaluate(df, booster)
      logger.info("Evaluating trained model...")
      evaluation_split = Ltr::Data::Splits.evaluation_in(df, config)
      metrics = Ltr::Train::XgbEvaluator.call(config, booster, df: df, split: evaluation_split)
      optimization_split_metrics = Ltr::Train::OptimizationSplitReport.call(config, df, booster, metrics, evaluation_split)
      [metrics, optimization_split_metrics]
    end

    def deploy_locally_if_configured(booster, metrics)
      unless config.local_deploy_enabled?
        logger.info("Local deployment disabled by config (deploy.local=false). Skipping.")
        return { deployed: false, reason: :not_configured }
      end

      if config.local_deploy_path.blank?
        raise Ltr::ConfigurationError, "deploy.local_path is required when deploy.local is true"
      end

      deploy_metric = Ltr::Train::DeployMetric.call(config, metrics)
      return skip_local_deploy_below_threshold(deploy_metric) unless deploy_metric[:met]

      logger.info("Saving model locally to #{config.local_deploy_path}...")
      info = Ltr::Deploy::LocalDeployer.call(config: config, booster: booster)
      logger.info("Local deployment info: #{info.inspect}")

      { deployed: true, reason: :local_saved, path: info[:path] }
    end

    def skip_local_deploy_below_threshold(deploy_metric)
      logger.info do
        "#{deploy_metric[:metric_name]}=#{deploy_metric[:score]} < #{deploy_metric[:threshold]} → not saving the model locally"
      end
      Ltr::Train::DeployMetric.below_threshold_result(deploy_metric)
    end

    def logger
      Ltr.config.logger
    end
end
