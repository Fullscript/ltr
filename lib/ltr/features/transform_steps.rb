# frozen_string_literal: true

# Applies saved feature transform steps to one value.
# A step is a hash with string keys: `feature`, `transform`, and `mean` and `std` for `z_score`.

module Ltr::Features::TransformSteps
  module_function

  # Runs every step for `feature` on `value`, in the order the steps were saved.
  # Only numeric values change. A value of another type comes back as it is.
  def apply(steps, feature, value)
    steps.reduce(value) do |current, step|
      (step["feature"] == feature) ? apply_step(step, current) : current
    end
  end

  # `log1p` and `sqrt` leave negative values as they are. `z_score` gives 0.0 for a present value when
  # `std` is 0. A `NaN` stays `NaN`, so a missing value is never turned into 0.0.
  # Raises `ArgumentError` for an unknown transform.
  def apply_step(step, value)
    return value unless value.is_a?(Numeric)

    case step["transform"]
    when "log1p" then (value >= 0) ? Math.log(value + 1) : value
    when "sqrt" then (value >= 0) ? Math.sqrt(value) : value
    when "z_score"
      return value if value.is_a?(Float) && value.nan?

      step["std"].zero? ? 0.0 : (value - step["mean"]) / step["std"]
    else
      raise ArgumentError, "Unknown feature transformation: #{step["transform"]}."
    end
  end
end
