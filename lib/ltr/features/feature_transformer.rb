# frozen_string_literal: true

# Applies the configured transforms, such as log1p, sqrt and z-score, to feature columns.

class Ltr::Features::FeatureTransformer
  extend Ltr::Callable

  # The steps `call` applied, in order, as `TransformSteps` hashes.
  attr_reader :steps

  def initialize(aggregated_data, config:)
    @aggregated_data = aggregated_data
    @config = config
    @steps = []
  end

  # Applies each configured transform to its features in place and returns the same data.
  # Only numeric values change. `log1p` and `sqrt` also leave negative values as they are.
  # A `z_score` mean and std skip NaN values. A column with no value other than NaN gets no step, so it stays NaN.
  # It skips features that are not in `all_features`, with a warning.
  # Raises `ArgumentError` for an unknown transform, but only when the transform lists a feature that is in `all_features`.
  # Raises `ArgumentError` when any transform is configured and the data is not a `RowStore`.
  def call
    transformations = @config.feature_transformations
    return @aggregated_data if transformations.blank?

    raise ArgumentError, "Aggregated data must be a RowStore" unless aggregated_data.is_a?(Ltr::Data::RowStore)

    known_features = config.all_features.map(&:to_sym).to_set

    transformations.each do |transform_name, feature_names|
      known, unknown = feature_names.partition { |name| known_features.include?(name.to_sym) }
      unknown.each { |name| logger.warn("Feature '#{name}' listed in feature_transformations is not in all_features, skipping") }
      next if known.empty?

      apply_transformation(transform_name, known.map(&:to_sym))

      logger.info("Applied '#{transform_name}' transformation to #{feature_names.length} features: #{feature_names.join(", ")}")
    end

    @aggregated_data
  end

  private

    attr_reader :aggregated_data, :config

    def apply_transformation(transform_name, feature_syms)
      new_steps = build_steps(transform_name, feature_syms)
      new_steps.each { |step| apply_step(step) }
      @steps.concat(new_steps)
    end

    def build_steps(transform_name, feature_syms)
      case transform_name
      when "log1p", "sqrt"
        feature_syms.select { |feat| column?(feat) }.map { |feat| { "feature" => feat.to_s, "transform" => transform_name } }
      when "z_score"
        compute_feature_stats(feature_syms).map do |feat, (mean, std)|
          { "feature" => feat.to_s, "transform" => transform_name, "mean" => mean, "std" => std }
        end
      else
        raise ArgumentError, "Unknown feature transformation: #{transform_name}."
      end
    end

    def column?(feat)
      aggregated_data.keys.include?(feat)
    end

    def apply_step(step)
      aggregated_data.update_column(step["feature"].to_sym) do |value, _index|
        value.is_a?(Numeric) ? Ltr::Features::TransformSteps.apply_step(step, value) : value
      end
    end

    def compute_feature_stats(feature_syms)
      feature_syms.each_with_object({}) do |feat, stats|
        # NaN is a missing value. One NaN in the mean would make the step's stats NaN, which `JSON.generate` cannot write.
        values = aggregated_data.pluck(feat).select { |value| value.is_a?(Numeric) && !(value.respond_to?(:nan?) && value.nan?) }
        next if values.empty?

        mean = values.sum.to_f / values.length
        variance = values.sum { |v| (v - mean)**2 } / values.length
        stats[feat] = [mean, Math.sqrt(variance)]
      end
    end

    def logger
      Ltr.config.logger
    end
end
