# frozen_string_literal: true

module Ltr::Optimize::BaseHyperparameters
  def self.prepare(hyperparameters)
    hyperparameters.transform_keys(&:to_sym).compact
  end
end
