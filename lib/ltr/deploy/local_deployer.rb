# frozen_string_literal: true

# Saves the trained model to a local file path.

class Ltr::Deploy::LocalDeployer
  extend Ltr::Callable

  def initialize(config:, booster:)
    @config = config
    @booster = booster
  end

  # Saves the model to `deploy.local_path` and returns `{ path: }`. A relative path starts at `Ltr.config.root`.
  # The feature transform steps and the one-hot column names from training are stored in the model file.
  # So is the feature store, when `feature_store.include_in_deployment` is `true`.
  # The feature store is removed from the booster after the save, so a SageMaker deploy of the same booster does not carry it.
  # It writes a temp file and renames it, so a reader never sees a half-written model.
  # Raises `Ltr::ConfigurationError` if `deploy.local` is not `true` or `deploy.local_path` is blank.
  # The same error is raised if the local `.serving.json` is missing or S3 returns `NoSuchKey` for it.
  def call
    validate!
    path = config.local_deploy_path
    FileUtils.mkdir_p(File.dirname(path))
    dataset = Ltr::Features::TransformStore.read_dataset(config)
    Ltr::Features::TransformStore.write_model_attributes(booster, config, dataset)
    Ltr::Features::TransformStore.write_model_feature_store(booster, Ltr::Deploy::FeatureStoreDeployer.for_deployment(config, dataset: dataset))
    save_atomically(path)
    logger.info("Model saved locally to #{path}")

    { path: path }
  ensure
    Ltr::Features::TransformStore.write_model_feature_store(booster, nil)
  end

  private

    attr_reader :config, :booster

    def save_atomically(path)
      extension = File.extname(path)
      temp_path = File.join(File.dirname(path), "#{File.basename(path, extension)}.#{SecureRandom.hex(8)}.tmp#{extension}")
      booster.save_model(temp_path)
      File.rename(temp_path, path)
    ensure
      FileUtils.rm_f(temp_path) if temp_path
    end

    def validate!
      unless config.local_deploy_enabled?
        raise Ltr::ConfigurationError, "deploy.local must be true to save a model locally"
      end

      if config.local_deploy_path.blank?
        raise Ltr::ConfigurationError, "deploy.local_path is required when deploy.local is true"
      end
    end

    def logger
      Ltr.config.logger
    end
end
