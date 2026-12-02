# frozen_string_literal: true

class Ltr::DatasetAggregation::DatasetBuilder
  # Sums the action counts for each document across the train-split queries and writes the totals to every row of that document.
  class BehaviouralFeatureBuilder
    def initialize(context)
      @context = context
    end

    # Replaces the `*_count` columns of each row with the train-split totals for its document.
    # Adds each `conversion_features` rate when its columns exist, and sets it for a document only when the denominator total is above 0.
    # A document with no train rows gets nil for each `*_count` and each conversion feature.
    # Its totals over its val and test rows go to `context.fallback_feature_totals` for the feature store. Documents with train rows get no entry there.
    # The rows need a `split` column. Returns the same row store.
    def call(aggregated_data)
      count_features = aggregated_data.keys.select { |key| key.to_s.end_with?("_count") }
      conversion_features = usable_conversion_features(count_features)
      doc_ids = aggregated_data.pluck(context.doc_id_field.to_sym)
      totals_by_doc, held_out_totals_by_doc = sum_counts_by_doc(aggregated_data, doc_ids, count_features)
      totals_by_doc.each_value { |totals| add_conversion_features!(totals, conversion_features) }
      context.fallback_feature_totals = fallback_totals_by_doc(held_out_totals_by_doc, conversion_features, totals_by_doc.keys)
      merge_behavioural_features(aggregated_data, doc_ids, totals_by_doc, count_features, conversion_features.map { |feature| feature["name"].to_sym })
    end

    private

      attr_reader :context

      def usable_conversion_features(count_features)
        (context.config.dataset_builder["conversion_features"] || []).select do |feature_config|
          %w[denominator numerator].all? do |role|
            next true if count_features.include?(feature_config[role].to_sym)

            context.logger.warn("conversion_features: #{role} '#{feature_config[role]}' not found in features for '#{feature_config["name"]}'")
            false
          end
        end
      end

      def sum_counts_by_doc(aggregated_data, doc_ids, count_features)
        splits = aggregated_data.pluck(:split)
        counts = count_features.index_with { |feature| aggregated_data.pluck(feature) }
        train_totals = {}
        held_out_totals = {}
        doc_ids.each_index do |index|
          target = (splits[index] == Ltr::Data::Splits::TRAIN) ? train_totals : held_out_totals
          totals = target[doc_ids[index]] ||= count_features.index_with(0)
          count_features.each { |feature| totals[feature] += counts[feature][index] || 0 }
        end
        [train_totals, held_out_totals]
      end

      def fallback_totals_by_doc(held_out_totals_by_doc, conversion_features, train_doc_ids)
        fallback_totals = held_out_totals_by_doc.except(*train_doc_ids)
        fallback_totals.each_value { |totals| add_conversion_features!(totals, conversion_features) }
        fallback_totals.transform_values { |totals| totals.transform_keys(&:to_s) }
      end

      def add_conversion_features!(totals, conversion_features)
        conversion_features.each do |feature_config|
          denominator = totals[feature_config["denominator"].to_sym]
          next unless denominator > 0

          totals[feature_config["name"].to_sym] = totals[feature_config["numerator"].to_sym].to_f / denominator
        end
      end

      def merge_behavioural_features(aggregated_data, doc_ids, totals_by_doc, count_features, conversion_feature_names)
        no_train_totals = (count_features + conversion_feature_names).index_with(nil).freeze
        features_by_doc = totals_by_doc.transform_values { |totals| no_train_totals.merge(totals) }
        doc_ids.each_with_index do |doc_id, index|
          aggregated_data.merge_row(index, features_by_doc.fetch(doc_id, no_train_totals))
        end
        aggregated_data
      end
  end
end
