# frozen_string_literal: true

# Base class for feature selection strategies with shared scoring, ranking and a lookup by name.

class Ltr::Optimize::FeatureSelection::Strategy
  STRATEGIES = {
    "greedy_backward" => "GreedyBackward",
    "importance_ranked" => "ImportanceRanked",
    "rfe" => "Rfe",
  }.freeze

  DEFAULT = "greedy_backward"
  IMPORTANCE_TYPE = "total_gain"
  FEATURE_INDEX_KEY = /\Af(\d+)\z/

  # Returns a new strategy for `name`, or a `greedy_backward` one when `name` is nil.
  # `options` are passed to the strategy: `trial:`, `min_features:` and `complexity_penalty:`.
  # Raises `Ltr::ConfigurationError` for an unknown name.
  def self.build(name, **options)
    validate!(name)

    Ltr::Optimize::FeatureSelection.const_get(STRATEGIES.fetch(name.nil? ? DEFAULT : name.to_s)).new(**options)
  end

  # Raises `Ltr::ConfigurationError` for an unknown name. A nil name is allowed.
  def self.validate!(name)
    return if name.nil? || known?(name)

    raise Ltr::ConfigurationError,
      "optimization.feature_selection.strategy must be one of " \
      "#{STRATEGIES.keys.join(", ")} (got #{name.inspect})"
  end

  # Returns true when `name` is a registered strategy name.
  def self.known?(name)
    STRATEGIES.key?(name.to_s)
  end

  def initialize(trial:, min_features:, complexity_penalty:)
    @trial = trial
    @min_features = min_features
    @complexity_penalty = complexity_penalty
  end

  # Subclasses return the selected feature list. The base class raises `NotImplementedError`.
  def call(features)
    raise NotImplementedError, "#{self.class} must implement #call"
  end

  private

    attr_reader :trial, :min_features, :complexity_penalty

    def sweep(features)
      current, model = evaluate_all_features(features)
      best = current
      logger.info("Score with all #{features.size} features - Penalized score: #{best[:score].round(4)}, Raw score: #{best[:raw_score].round(4)}")

      while current[:features].size > min_features
        candidate, candidate_model = evaluate_with_model(next_set(current[:features], model))
        break if candidate.nil?

        current = candidate
        model = candidate_model
        logger.info("#{current[:features].size} features - Penalized score: #{current[:score].round(4)}, Raw score: #{current[:raw_score].round(4)}")

        # `>=` keeps the smaller set when scores tie.
        best = current if current[:score] >= best[:score]
      end

      log_selection(best)
      best[:features]
    end

    def next_set(_remaining, _model)
      raise NotImplementedError, "#{self.class} must implement #next_set"
    end

    def evaluate_all_features(features)
      evaluate_with_model(features) ||
        raise(Ltr::Error, "No valid feature selection trial: the model on all #{features.size} features has non-finite XGBoost position bias")
    end

    def evaluate(features)
      result, = evaluate_with_model(features)
      result
    end

    def evaluate_with_model(features)
      raw_score, model = trial.call(features)

      [{ features: features, score: penalized(raw_score, features.size), raw_score: raw_score }, model]
    rescue Ltr::Train::XgbTrainer::InvalidPositionBiasError => error
      logger.warn("Rejected feature set #{features}: #{error.message}")
      nil
    end

    def log_selection(result)
      logger.info("Final feature set: #{result[:features]}")
      logger.info("Feature count: #{result[:features].size}, Penalized score: #{result[:score].round(4)}, Raw score: #{result[:raw_score].round(4)}")
    end

    def penalized(raw_score, feature_count)
      raw_score - (feature_count * complexity_penalty)
    end

    def rank(model, features)
      scores = importance_scores(model, features)
      positions = features.each_with_index.to_h

      features.sort_by { |feature| [-scores.fetch(feature, 0.0), positions.fetch(feature)] }
    end

    def importance_scores(model, features)
      model.score(importance_type: IMPORTANCE_TYPE).to_h do |key, value|
        index = key.to_s[FEATURE_INDEX_KEY, 1]
        [index ? features[index.to_i] : key, value]
      end
    end

    def logger
      Ltr.config.logger
    end
end
