# frozen_string_literal: true

module Ltr::Ssm::HyperparameterOverrides
  # Limits SSM overrides to searched keys so edits to other config values take effect without updating SSM.
  def self.merge(config, stored_hyperparameters)
    search_space = config.optimization["hyperparameter_search_space"] || {}
    searched_keys = search_space.keys.map(&:to_s)
    config_values = config.hyperparameters.transform_keys(&:to_s)
    stored_values = stored_hyperparameters.transform_keys(&:to_s)
    applied = stored_values.slice(*searched_keys)
    ignored_keys = (stored_values.keys - searched_keys).select { |key| stored_values[key] != config_values[key] }
    if ignored_keys.any?
      ignored = ignored_keys.map do |key|
        config_value = config_values.key?(key) ? config_values[key].inspect : "(not set)"
        "#{key}: ssm=#{stored_values[key].inspect} config=#{config_value}"
      end
      Ltr.config.logger.warn("Ignored SSM hyperparameters outside the search space: #{ignored.join(", ")}")
    end
    Ltr.config.logger.info("Applied #{applied.size} SSM hyperparameters")
    config_values.merge(applied)
  end
end
