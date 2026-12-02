# frozen_string_literal: true

# Defines the hyperparameter ranges and converts points between real values and unit vectors.

class Ltr::Optimize::SearchSpace
  LOG_SCALE_MIN_RATIO = 20

  # Raises `Ltr::ConfigurationError` naming `label` unless `space` is a non-empty hash of name to `{ "min" =>, "max" => }`.
  # Each bound must be a number, and `min` must be at most `max`.
  def self.validate!(space, label)
    raise Ltr::ConfigurationError, "#{label} must be a non-empty hash (got #{space.inspect})" unless space.is_a?(Hash) && space.any?

    space.each do |name, bounds|
      raise Ltr::ConfigurationError, "#{label}.#{name} must be a hash with min and max (got #{bounds.inspect})" unless bounds.is_a?(Hash)

      %w[min max].each do |bound|
        raise Ltr::ConfigurationError, "#{label}.#{name}.#{bound} must be a number (got #{bounds[bound].inspect})" unless bounds[bound].is_a?(Numeric)
      end
      raise Ltr::ConfigurationError, "#{label}.#{name} min must be at most max (got #{bounds["min"]} and #{bounds["max"]})" if bounds["min"] > bounds["max"]
    end
  end

  # `param_space` maps a name to `{ min:, max: }`. A parameter is an integer when both bounds are integers.
  # It uses a log scale when both bounds are positive and `max / min` is at least `LOG_SCALE_MIN_RATIO`.
  def initialize(param_space, random_seed: nil)
    @parameter_definitions = build_parameter_definitions(param_space)
    @parameter_names = @parameter_definitions.keys
    @random_number_generator = Random.new(random_seed) if random_seed
  end

  # Returns a hash of parameter name to a random value inside its range. Both ends are included for integers.
  def random_point
    parameter_values = {}

    @parameter_names.each do |parameter_name|
      parameter_definition = @parameter_definitions[parameter_name]
      random_value = generate_random_value_for_parameter(parameter_definition)
      parameter_values[parameter_name] = random_value
    end

    parameter_values
  end

  # Returns the parameter values as an array of numbers from 0 to 1, one per parameter, in `param_space` order.
  # A value outside its range is not clamped, so it can fall outside 0 to 1.
  def to_unit_vector(parameter_values)
    unit_vector = []

    @parameter_names.each do |parameter_name|
      parameter_definition = @parameter_definitions[parameter_name]
      normalized_value = normalize_parameter_to_unit_range(parameter_values[parameter_name], parameter_definition)
      unit_vector << normalized_value
    end

    unit_vector
  end

  # Returns a hash of parameter name to value from an array of numbers from 0 to 1.
  # Integer parameters are rounded and kept inside their bounds. Float parameters are not clamped.
  def from_unit_vector(unit_vector)
    parameter_values = {}

    @parameter_names.each_with_index do |parameter_name, vector_index|
      parameter_definition = @parameter_definitions[parameter_name]
      unit_value = unit_vector[vector_index]
      parameter_value = scale_unit_value_to_parameter_range(unit_value, parameter_definition)
      parameter_values[parameter_name] = parameter_value
    end

    parameter_values
  end

  # Returns `n` parameter hashes. Each parameter's unit range is cut into `n` equal slices, and each slice is used once.
  # The slices are shuffled separately for each parameter. Log scaled parameters are cut in log space.
  def latin_hypercube_sample(n)
    samples_by_parameter = @parameter_names.map do
      stratified_unit_samples(n).shuffle(random: shuffle_rng)
    end

    samples_by_parameter.transpose.map { |unit_vector| from_unit_vector(unit_vector) }
  end

  private

    def build_parameter_definitions(param_space)
      param_space.transform_values do |param_config|
        min_value = param_config[:min]
        max_value = param_config[:max]
        parameter_type = determine_parameter_type(min_value, max_value)
        parameter_scale = determine_parameter_scale(min_value, max_value)
        { min: min_value, max: max_value, type: parameter_type, scale: parameter_scale }
      end
    end

    def determine_parameter_type(min_value, max_value)
      (min_value.is_a?(Integer) && max_value.is_a?(Integer)) ? :int : :float
    end

    def determine_parameter_scale(min_value, max_value)
      return :linear unless min_value.is_a?(Numeric) && max_value.is_a?(Numeric)
      return :linear unless min_value.positive? && max_value.positive?
      return :linear if max_value.to_f / min_value.to_f < LOG_SCALE_MIN_RATIO

      :log
    end

    def generate_random_value_for_parameter(parameter_definition)
      if parameter_definition[:type] == :int && parameter_definition[:scale] != :log
        return random_generator.rand(parameter_definition[:min]..parameter_definition[:max])
      end

      scale_unit_value_to_parameter_range(random_generator.rand, parameter_definition)
    end

    def stratified_unit_samples(n)
      (0...n).map { |i| (i + random_generator.rand) / n.to_f }
    end

    def random_generator
      @random_number_generator || Random
    end

    def shuffle_rng
      @shuffle_rng ||= @random_number_generator || Random.new
    end

    def normalize_parameter_to_unit_range(parameter_value, parameter_definition)
      min_value = parameter_definition[:min].to_f
      max_value = parameter_definition[:max].to_f

      if parameter_definition[:scale] == :log
        log_min = Math.log(min_value)
        log_max = Math.log(max_value)
        log_range = log_max - log_min
        log_range.zero? ? 0.0 : (Math.log(parameter_value.to_f) - log_min) / log_range
      else
        range = max_value - min_value
        range.zero? ? 0.0 : (parameter_value.to_f - min_value) / range
      end
    end

    def scale_unit_value_to_parameter_range(unit_value, parameter_definition)
      min_value = parameter_definition[:min].to_f
      max_value = parameter_definition[:max].to_f

      if parameter_definition[:scale] == :log
        log_min = Math.log(min_value)
        log_max = Math.log(max_value)
        scaled_value = Math.exp(log_min + unit_value.to_f * (log_max - log_min))
      else
        range = max_value - min_value
        scaled_value = min_value + unit_value.to_f * range
      end

      if parameter_definition[:type] == :int
        convert_to_integer_within_bounds(scaled_value, parameter_definition)
      else
        scaled_value
      end
    end

    def convert_to_integer_within_bounds(scaled_value, parameter_definition)
      scaled_value.round.clamp(parameter_definition[:min], parameter_definition[:max])
    end
end
