# frozen_string_literal: true

# Scores how much a point is expected to beat the best value so far.

module Ltr::Optimize::ExpectedImprovement
  module_function

  # Returns the expected improvement of the point over `best_value_so_far - exploration_parameter * gaussian_process.output_std`.
  # The result is never negative.
  # A larger `exploration_parameter` favors points that are more uncertain.
  def score(gaussian_process, unit_vector, best_value_so_far, exploration_parameter)
    predicted_mean, predicted_variance = gaussian_process.predict(unit_vector)
    predicted_std = Math.sqrt(predicted_variance)

    # The optimizer minimizes, so improvement means a prediction below the best value.
    improvement_threshold = best_value_so_far - exploration_parameter * gaussian_process.output_std
    expected_improvement_raw = improvement_threshold - predicted_mean
    standardized_score = expected_improvement_raw / predicted_std
    improvement = expected_improvement_raw * standard_normal_cdf(standardized_score) +
      predicted_std * standard_normal_pdf(standardized_score)
    improvement.clamp(0.0, Float::INFINITY)
  end

  # Returns the standard normal density at `z_score`.
  def standard_normal_pdf(z_score)
    Math.exp(-0.5 * z_score * z_score) / Math.sqrt(2.0 * Math::PI)
  end

  # Returns the standard normal cumulative probability at `z_score`.
  def standard_normal_cdf(z_score)
    0.5 * (1.0 + Math.erf(z_score / Math.sqrt(2.0)))
  end
end
