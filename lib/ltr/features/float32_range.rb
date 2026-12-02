# frozen_string_literal: true

# Limits a number to the float32 range, which is the range of the XGBoost matrix.
# This must match `FLOAT32_MAX` and `_clamp_to_float32` in deploy/artifacts/code/inference.py.
# `float32_max` in spec/fixtures/serving_rows.json checks that both constants have the same value.

module Ltr::Features::Float32Range
  FLOAT32_MAX = 3.4028234663852886e38

  module_function

  # Returns `value` limited to plus or minus `FLOAT32_MAX`. An infinity becomes the matching limit.
  # `nil` and `NaN` come back as they are, because XGBoost reads them as missing.
  def clamp(value)
    return value unless value.is_a?(Numeric)
    return value if value.is_a?(Float) && value.nan?

    value.clamp(-FLOAT32_MAX, FLOAT32_MAX).to_f
  end
end
