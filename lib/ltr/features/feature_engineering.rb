# frozen_string_literal: true

# Adds derived features such as rank and relative score for each query.

class Ltr::Features::FeatureEngineering
  # These constants and the rank math must match deploy/artifacts/code/inference.py.
  AVAILABLE_METHODS = %w[rank relative_score].freeze
  BM25_FEATURE_PREFIX = "bm25_"
  FEATURE_ENGINEERING_EXCLUDED = %w[bm25_fields_matched].freeze
  ADDITIONAL_ENGINEERED_FEATURES = %w[relevancy].freeze

  class << self
    # Raises ArgumentError when `methods` names a method other than `rank` or `relative_score`. Blank `methods` pass.
    def validate_methods!(methods)
      return if methods.blank?

      unknown_methods = methods - AVAILABLE_METHODS
      return if unknown_methods.empty?

      raise ArgumentError,
        "Unknown feature engineering method: #{unknown_methods.join(", ")}. " \
        "Available methods: #{AVAILABLE_METHODS.join(", ")}"
    end

    # Returns the names of the features that `methods` would add, such as `bm25_title_rank`.
    # Only `feature_names` that pass `engineerable?` get derived names.
    # Returns an empty array when there are no methods.
    def derived_feature_names(feature_names, methods)
      return [] if methods.blank?

      engineerable = feature_names.select { |feature| engineerable?(feature) }
      methods.flat_map { |method| engineerable.map { |feature| "#{feature}_#{method}" } }
    end

    # True for a name that starts with `bm25_` (except `bm25_fields_matched`) and for `relevancy`.
    def engineerable?(feature)
      name = feature.to_s
      return false if FEATURE_ENGINEERING_EXCLUDED.include?(name)

      name.start_with?(BM25_FEATURE_PREFIX) || ADDITIONAL_ENGINEERED_FEATURES.include?(name)
    end

    # Adds the configured derived columns to each query's rows in place and returns the same data.
    # Only columns that pass `engineerable?` get derived columns. Rows are grouped by `:qid`.
    # A value that is nil or NaN is a missing score. Its derived values are NaN and it does not change the other rows. When methods are configured, `aggregated_data` must be a `Ltr::Data::RowStore`.
    def engineer_features(aggregated_data, config)
      methods = config.feature_engineering
      return aggregated_data if methods.blank?

      raise ArgumentError, "Aggregated data must be a RowStore" unless aggregated_data.is_a?(Ltr::Data::RowStore)

      engineerable_features = aggregated_data.keys.select { |feature| engineerable?(feature) }
      return aggregated_data if engineerable_features.empty?

      engineer_by_qid(aggregated_data, engineerable_features, methods)

      aggregated_data
    end

    # Adds the derived fields that `feature_names` asks for to each inference item in place and returns the items.
    # An item without a `fields` list gets no new fields, and its score is missing.
    # A base field an item lacks, or holds as nil, is a missing score.
    # A missing score gets NaN rank and relative_score and does not change the other items. A real 0.0 keeps rank -1 and relative_score 0.0.
    # An infinite score or one past the float32 range is clamped to plus or minus `Float32Range::FLOAT32_MAX` before the rank and relative score are computed.
    def engineer_features_for_items(items, feature_names)
      return items if items.blank?

      engineering_map = detect_engineering_from_feature_names(feature_names)
      return items if engineering_map.empty?

      field_lookups = build_field_lookups(items)

      engineering_map.each do |base_feature, methods|
        scores = extract_scores(field_lookups, base_feature)
        append_engineered_features(items, base_feature, methods, scores)
      end

      items
    end

    # Returns a hash of base feature name to the methods that `feature_names` asks for, such as `{ "bm25_title" => ["rank"] }`.
    def detect_engineering_from_feature_names(feature_names)
      engineering_map = {}

      feature_names.each do |name|
        name_str = name.to_s

        AVAILABLE_METHODS.each do |method|
          suffix = "_#{method}"
          next unless name_str.end_with?(suffix)

          base_name = name_str.chomp(suffix)
          next unless engineerable?(base_name)

          (engineering_map[base_name] ||= []) << method
        end
      end

      engineering_map
    end

    # `case` compares with the literal as receiver, so a custom `==` cannot pass as a boolean.
    def request_float(value)
      case value
      when true then 1.0
      when false then 0.0
      else Float(value)
      end
    end

    # Internal. Scores must be floats or nil. Both nil and NaN denote a missing score.
    def compute_method(method, scores)
      case method
      when "rank"
        compute_rank(scores)
      when "relative_score"
        compute_relative_score(scores)
      end
    end

    private

      def engineer_by_qid(row_store, engineerable_features, methods)
        row_indices_by_qid = Hash.new { |groups, qid| groups[qid] = [] }
        row_store.length.times { |index| row_indices_by_qid[row_store.row_at(index)[:qid]] << index }

        row_indices_by_qid.each_value do |row_indices|
          rows = row_indices.map { |index| row_store.row_at(index) }
          apply_engineering_methods(rows, engineerable_features, methods)
          rows.zip(row_indices) { |row, index| row_store.merge_row(index, row) }
        end
      end

      def apply_engineering_methods(query_docs, engineerable_features, methods)
        engineerable_features.each do |feature_name|
          scores = query_docs.map { |doc| doc[feature_name]&.to_f }

          methods.each do |method|
            derived_name = :"#{feature_name}_#{method}"
            derived_values = compute_method(method, scores)

            query_docs.each_with_index do |doc, idx|
              doc[derived_name] = derived_values[idx]
            end
          end
        end
      end

      # Ties share the lowest rank (1, 2, 2, 4). Scores that are zero or negative get -1. A missing score gets NaN.
      def compute_rank(scores)
        descending = scores.select { |score| score&.positive? }.sort.reverse

        rank_by_score = {}
        descending.each_with_index { |score, index| rank_by_score[score] ||= index + 1 }

        scores.map do |score|
          next Float::NAN if missing_score?(score)

          score.positive? ? rank_by_score[score] : -1
        end
      end

      # The largest present score is the divisor. A missing score gets NaN.
      def compute_relative_score(scores)
        max_score = scores.reject { |score| missing_score?(score) }.max || 0.0

        scores.map do |score|
          next Float::NAN if missing_score?(score)

          (max_score <= 0.0) ? 0.0 : (score / max_score).round(3)
        end
      end

      def missing_score?(score)
        score.nil? || score.nan?
      end

      def build_field_lookups(items)
        items.map do |item|
          fields = item["fields"] || []
          fields.to_h { |f| [f["name"], f["value"]] }
        end
      end

      def extract_scores(field_lookups, feature_name)
        field_lookups.map do |lookup|
          value = lookup[feature_name]
          Ltr::Features::Float32Range.clamp(request_float(value)) unless value.nil?
        end
      end

      def append_engineered_features(items, base_feature, methods, scores)
        methods.each do |method|
          new_feature_name = "#{base_feature}_#{method}"
          new_feature_values = compute_method(method, scores)

          items.each_with_index do |item, idx|
            fields = item["fields"] || []
            fields << { "name" => new_feature_name, "value" => new_feature_values[idx] }
          end
        end
      end
  end
end
