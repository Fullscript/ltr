# frozen_string_literal: true

# Reranks items with a locally saved XGBoost model.

class Ltr::Inference::LocalReranker
  extend Ltr::Callable

  ModelAssets = Struct.new(:model, :feature_transforms, :one_hot_columns, :feature_store)

  class << self
    # Clears the cached models.
    def reset!
      models_mutex.synchronize { models.clear }
    end

    # Returns the cached `ModelAssets` for `path`. It loads them on first use and keeps them until `reset!`.
    def model_fn(path)
      models_mutex.synchronize do
        models[path] ||= begin
          booster = XGBoost::Booster.new(model_file: path)
          raise Ltr::ConfigurationError, "#{path} has no feature names. Train it again." if booster.feature_names.blank?

          ModelAssets.new(
            booster,
            Ltr::Features::TransformStore.read_model_steps(booster),
            Ltr::Features::TransformStore.read_model_one_hot_columns(booster).to_set,
            Ltr::Features::TransformStore.read_model_feature_store(booster)
          )
        end
      end
    end

    # Predictions share the lock because one cached booster serves every thread.
    def predict(model, dmatrix)
      models_mutex.synchronize { model.predict(dmatrix) }
    end

    private

      def models
        @models ||= {}
      end

      def models_mutex
        @models_mutex ||= Mutex.new
      end
  end

  def initialize(items, config, custom_model_path = nil)
    @items = items
    @config = config
    @custom_model_path = custom_model_path
  end

  # Scores the items with the local model and returns a hash with `"items"` and `"took_seconds"`.
  # `"items"` holds `{ "item", "score" }` entries, best first. Equal scores keep the request order. An empty request returns empty `"items"`.
  # It builds the rank features first. Then it runs each request value through the transform steps stored in the model file.
  # A feature the request leaves out or sends as `nil` or `NaN` is read from the model's feature store by item id as a string. A stored value is not transformed again.
  # A one-hot column that the model file lists and neither the request nor the store has counts as a raw 0.
  # Any other missing value stays `nil`.
  # An infinite value or one past the float32 range is clamped to plus or minus `Ltr::Features::Float32Range::FLOAT32_MAX`, both when it is read and after the transform steps, and is still scored.
  # A numeric string in a field the model uses becomes a float. Text in a field the model does not use is ignored.
  # `"took_seconds"` holds the run time after the model is loaded.
  # Raises `ArgumentError` for items that are not an array, for a non-numeric string in a field the model uses, and for a boolean in any field.
  # Raises `Ltr::ConfigurationError` when there is no custom model path and no `deploy.local` with `deploy.local_path`, and when the model file has no feature names.
  def call
    checked_items = input_fn
    validate_local_deploy!
    predict_fn(checked_items, self.class.model_fn(model_path))
  end

  private

    attr_reader :items, :config, :custom_model_path

    def input_fn
      raise ArgumentError, "Items must be an Array" unless items.is_a?(Array)

      items.map do |item|
        item = item.transform_keys(&:to_s)
        (item["fields"] || []).map! { |field| field.transform_keys(&:to_s) }.each do |field|
          raise ArgumentError, "Field #{field["name"]} of item #{item["id"]} is a boolean. Send a number." if [true, false].include?(field["value"])
        end
        item
      end
    end

    def validate_local_deploy!
      return if custom_model_path.present?
      return if config.local_deploy_enabled? && config.local_deploy_path.present?

      raise Ltr::ConfigurationError,
        "Local inference requires deploy.local=true and deploy.local_path, or an explicit custom model path"
    end

    def predict_fn(items, assets)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      return output_fn([], [], started) if items.empty?

      names = assets.model.feature_names
      Ltr::Features::FeatureEngineering.engineer_features_for_items(items, names)
      rows, ids = to_feature_matrix(items, names, assets)
      scores = self.class.predict(assets.model, XGBoost::DMatrix.new(rows))
      output_fn(ids, scores, started)
    end

    def to_feature_matrix(items, names, assets)
      rows = items.map do |item|
        field_dict = build_field_dictionary(item)
        names.map { |name| feature_value(name, field_dict[name], item["id"].to_s, assets) }
      end

      [rows, items.map { |item| item["id"] }]
    end

    def feature_value(name, value, item_id, assets)
      steps = assets.feature_transforms
      value = Ltr::Features::TransformSteps.apply(steps, name, request_number(value))
      value = assets.feature_store.dig(name, item_id) if value.nil?
      value = Ltr::Features::TransformSteps.apply(steps, name, 0.0) if value.nil? && assets.one_hot_columns.include?(name)
      Ltr::Features::Float32Range.clamp(value)
    end

    def request_number(value)
      return nil if value.nil?

      number = Float(value)
      number.nan? ? nil : Ltr::Features::Float32Range.clamp(number)
    end

    def build_field_dictionary(item)
      (item["fields"] || []).to_h { |field| [field["name"], field["value"]] }
    end

    def output_fn(ids, scores, started)
      scored_items = ids.zip(scores).map { |id, score| { "item" => id.to_s, "score" => score.to_f } }

      {
        "items" => scored_items.sort_by.with_index { |item, index| [-item["score"], index] },
        "took_seconds" => Process.clock_gettime(Process::CLOCK_MONOTONIC) - started,
      }
    end

    def model_path
      custom_model_path || config.local_deploy_path
    end
end
