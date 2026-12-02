# frozen_string_literal: true

# Deploys the model only when the configured metric meets the minimum value.

class Ltr::Train::DeployGate
  extend Ltr::Callable

  def initialize(config, booster, metrics)
    @config = config
    @booster = booster
    @metrics = metrics
  end

  # Returns a hash with `deployed` and a `reason`.
  # With `deploy.enabled` false it skips with `:disabled` and checks no other setting.
  # It deploys to SageMaker when the `deploy.metric` score is at least `deploy.minimum_metric_value`. The reason is `:threshold_met` and the hash adds `endpoint`.
  # Below the minimum it skips with `:below_threshold` and adds `metric`, `score` and `threshold`.
  # Raises `StandardError` when `deploy.enabled` is not a boolean, or the minimum or metric is invalid or missing.
  def call
    inputs = validate_inputs!
    logger.debug { "Deployment inputs: #{inputs.inspect}" }

    return skip_deploy_disabled if inputs[:enabled] == false

    if inputs[:met]
      deploy(inputs)
    else
      skip_deploy_below_threshold(inputs)
    end
  end

  private

    attr_reader :config, :booster, :metrics

    def validate_inputs!
      logger.info("Validating deployment inputs...")
      enabled = config.deploy["enabled"]
      raise StandardError, "deploy.enabled must be true or false (got #{enabled.inspect})" unless [true, false].include?(enabled)

      if enabled == false
        logger.info("Deployment is disabled in configuration")
        return { enabled: false }
      end

      deploy_metric = Ltr::Train::DeployMetric.call(config, metrics)

      logger.info(
        "Deployment validation completed. Metric: #{deploy_metric[:metric_name]}, Score: #{deploy_metric[:score]}, Threshold: #{deploy_metric[:threshold]}"
      )
      { enabled: true }.merge(deploy_metric)
    end

    def skip_deploy_disabled
      logger.info { "Deployment disabled by config (deploy.enabled=false). Skipping." }
      logger.debug { "Result: deployed=false, metric=nil, threshold=nil, score=nil, reason=disabled" }
      { deployed: false, reason: :disabled }
    end

    def deploy(inputs)
      logger.info { "#{inputs[:metric_name]}=#{inputs[:score]} >= #{inputs[:threshold]} → deploying" }
      info = Ltr::Deploy::SagemakerDeployer.call(config: config, booster: booster)
      logger.info { "Deployment info: #{info.inspect}" }
      logger.debug { "Result: deployed=true, metric=#{inputs[:metric_name]}, threshold=#{inputs[:threshold]}, score=#{inputs[:score]}" }
      { deployed: true, reason: :threshold_met, endpoint: info }
    end

    def skip_deploy_below_threshold(inputs)
      logger.info { "#{inputs[:metric_name]}=#{inputs[:score]} < #{inputs[:threshold]} → not deploying" }
      logger.debug { "Result: deployed=false, metric=#{inputs[:metric_name]}, threshold=#{inputs[:threshold]}, score=#{inputs[:score]}" }
      Ltr::Train::DeployMetric.below_threshold_result(inputs)
    end

    def logger
      Ltr.config.logger
    end
end
