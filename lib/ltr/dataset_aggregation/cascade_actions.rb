# frozen_string_literal: true

# Finds which action count columns the conversion rate targets need.

module Ltr::DatasetAggregation::CascadeActions
  class << self
    # Returns the action names (without `_count`) used by the numerators and denominators of the rate targets.
    # The impression action is left out.
    def for(rate_targets)
      columns = rate_targets.flat_map { |rate| [rate["numerator"], rate["denominator"]] }.compact
      columns.map { |column| strip_count_suffix(column) }.uniq - [default_action]
    end

    # Returns the default count column followed by one `<action>_count` column per action.
    def count_columns(actions)
      [default_denominator] + actions.map { |action| :"#{action}_count" }
    end

    # Returns `"impression"`, the action behind the default `impression_count` column.
    def default_action
      strip_count_suffix(default_denominator)
    end

    # Returns one warning per numerator or denominator column whose action is not in `present_actions`.
    # The impression action is never reported.
    def absent_column_warnings(rate_targets, present_actions)
      rate_targets.flat_map do |rate|
        [rate["numerator"], rate["denominator"]].compact.filter_map do |column|
          action = strip_count_suffix(column)
          next if action == default_action || present_actions.include?(action)

          missing_column_warning(rate["name"], column)
        end
      end
    end

    # Returns the warning for a rate target column the dataset does not have.
    def missing_column_warning(rate_name, column)
      "conversion_rate_targets['#{rate_name}']: column '#{column}' not found, defaulting to 0"
    end

    # Returns the warning for UBI scores that the gem left out because their names are columns it writes itself.
    def shadowed_scores_warning(names)
      "UBI scores named #{names.map(&:to_s).sort.join(", ")} share a name with a column the gem writes itself. " \
        "The gem keeps its own value and leaves each score out. Rename a score to use it as a feature. Do not end the new name in _count."
    end

    private

      def default_denominator
        Ltr::DatasetAggregation::DatasetBuilder::LabelCreator::DEFAULT_DENOMINATOR
      end

      def strip_count_suffix(column)
        column.to_s.delete_suffix("_count")
      end
  end
end
