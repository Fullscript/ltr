# frozen_string_literal: true

class Ltr::DatasetAggregation::RequestFeatureEngineering
  ENGINEERING = Ltr::Features::FeatureEngineering
  DERIVED_SUFFIXES = ENGINEERING::AVAILABLE_METHODS.map { |method| "_#{method}" }.freeze

  def initialize(methods, reserved_names:)
    @methods = methods
    @suffixes = methods.map { |method| "_#{method}" }
    @reserved_names = reserved_names
  end

  def derive(displayed_scores)
    generated_by_doc = {}
    scores_by_feature(displayed_scores).each do |feature, by_doc|
      scores = by_doc.values
      @methods.each do |method|
        name = :"#{feature}_#{method}"
        next if @reserved_names.include?(name)

        values = ENGINEERING.compute_method(method, scores)
        by_doc.each_key.with_index do |doc_id, index|
          value = values[index]
          (generated_by_doc[doc_id] ||= {})[name] = value if value.finite?
        end
      end
    end
    generated_by_doc
  end

  def merge_columns!(columns, generated)
    columns.delete_if { |name, _| generated_name?(name) }
    columns.merge!(generated) if generated
  end

  def generated_name?(feature)
    return false if @reserved_names.include?(feature.to_sym)

    name = feature.to_s
    @suffixes.any? { |suffix| name.end_with?(suffix) && base_feature?(name.delete_suffix(suffix)) }
  end

  private

    def scores_by_feature(displayed_scores)
      by_feature = {}
      displayed_scores.each do |doc_id, scores|
        scores.each do |feature, raw_value|
          next unless base_feature?(feature.to_s)

          scalar = Ltr::DatasetAggregation::DerivedFeatures.scalar_score(raw_value)
          next unless scalar.is_a?(Numeric)

          score = scalar.to_f
          (by_feature[feature] ||= {})[doc_id] = score if score.finite?
        end
      end
      by_feature
    end

    def base_feature?(name)
      ENGINEERING.engineerable?(name) && !name.end_with?(*DERIVED_SUFFIXES) && !@reserved_names.include?(name.to_sym)
    end
end
