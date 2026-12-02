# frozen_string_literal: true

module Ltr::Ssm::ParameterPaths
  KEYS = {
    all_features: "all_features_param_path",
    feature_store_features: "feature_store_features_param_path",
    hyperparameters: "hyperparameters_param_path",
  }.freeze

  # Only the list `[]` is valid for `feature_store_features`, and it means no stored features.
  EMPTY_LIST_ALLOWED = %i[feature_store_features].freeze

  # Returns true when `value` is blank, unless it is `[]` for a key in `EMPTY_LIST_ALLOWED`.
  def self.missing_value?(parameter, value)
    return false if value == [] && EMPTY_LIST_ALLOWED.include?(parameter)

    value.blank?
  end
end
