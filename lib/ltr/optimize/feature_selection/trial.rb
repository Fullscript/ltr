# frozen_string_literal: true

# Trains a model on a feature set and returns its score and the model.

class Ltr::Optimize::FeatureSelection::Trial
  def initialize(dataset, config, hyperparameters:, metric_to_optimize:, evaluation_cache:, nthread: nil)
    @df = dataset.df
    @split_cache = dataset.split_cache
    @early_stopping_split = dataset.early_stopping_split
    @config = config
    @hyperparameters = hyperparameters
    @metric_to_optimize = metric_to_optimize
    @evaluation_cache = evaluation_cache
    @nthread = nthread
  end

  # Trains a model on `features` and returns `[score, model]`.
  # It trains on the train split and uses the early stopping split as the eval set.
  # The score is `metric_to_optimize` from the evaluation cache, so it comes from the cache's split.
  def call(features)
    dtrain = split_cache.dmatrix(Ltr::Data::Splits::TRAIN, features)
    deval = split_cache.dmatrix(early_stopping_split, features)
    model = Ltr::Train::XgbTrainer.train_model(dtrain, deval, hyperparameters, seed: config.seed, nthread:)
    scores = Ltr::Train::XgbEvaluator.evaluate_model(
      model,
      df,
      features,
      config,
      evaluation_cache: evaluation_cache
    )

    [scores.fetch(metric_to_optimize), model]
  end

  private

    attr_reader :df, :config, :hyperparameters, :metric_to_optimize, :evaluation_cache, :split_cache,
      :early_stopping_split, :nthread
end
