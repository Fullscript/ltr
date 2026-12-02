# frozen_string_literal: true

# Models the objective with a Gaussian process and predicts the mean and variance at a point.

class Ltr::Optimize::GaussianProcess
  MIN_PREDICTED_VARIANCE = 1e-12
  MIN_OUTPUT_STD = 1e-8

  # Tries each lengthscale and signal variance pair and returns the one with the highest log marginal likelihood.
  # The hash has `:kernel_lengthscale`, `:kernel_variance` and `:log_marginal_likelihood`.
  # It skips pairs that fail to factor.
  # When no pair works, it returns 0.3, 1.0 and negative infinity.
  def self.optimize_hyperparameters(inputs, outputs, noise_variance:,
    lengthscales: [0.05, 0.1, 0.2, 0.3, 0.5, 0.8],
    signal_variances: [0.3, 0.5, 1.0, 2.0])
    best = { kernel_lengthscale: 0.3, kernel_variance: 1.0, log_marginal_likelihood: -Float::INFINITY }

    lengthscales.product(signal_variances).each do |lengthscale, signal_variance|
      process = new(
        training_inputs: inputs,
        training_outputs: outputs,
        noise_variance: noise_variance,
        kernel_lengthscale: lengthscale,
        kernel_variance: signal_variance
      )
      likelihood = process.log_marginal_likelihood
      next unless likelihood > best[:log_marginal_likelihood]

      best = { kernel_lengthscale: lengthscale, kernel_variance: signal_variance, log_marginal_likelihood: likelihood }
    rescue RuntimeError
      next
    end

    best
  end

  # Factors the kernel matrix here, so it raises `RuntimeError` when the matrix cannot be factored.
  def initialize(training_inputs:, training_outputs:, noise_variance:, kernel_lengthscale:, kernel_variance:)
    @training_inputs = training_inputs
    @training_outputs = training_outputs
    @noise_variance = noise_variance
    @lengthscale = kernel_lengthscale
    @signal_variance = kernel_variance
    precompute_kernel_matrices!
  end

  attr_reader :output_std

  # Returns how well the model fits its training data. Higher is better.
  # Returns negative infinity when there is no training data.
  def log_marginal_likelihood
    return -Float::INFINITY if @cholesky_lower.nil? || @alpha_coefficients.nil?

    n = @centered_outputs.length

    data_fit = -0.5 * @centered_outputs.each_with_index.sum { |y, i| y * @alpha_coefficients[i] }

    complexity = -@cholesky_lower.each_with_index.sum { |row, i| Math.log(row[i]) }

    normalization = -n / 2.0 * Math.log(2.0 * Math::PI)

    data_fit + complexity + normalization
  end

  # Returns `[mean, variance]` predicted at the query point. The variance is never below `MIN_PREDICTED_VARIANCE * output_std**2`, so it is always above 0.
  # It needs at least one training point.
  def predict(query_point)
    k_star = @training_inputs.map { |training_point| rbf_kernel(training_point, query_point) }

    predicted_mean = @output_mean + @output_std * k_star.each_with_index.sum { |k, i| k * @alpha_coefficients[i] }

    query_self_covariance = @signal_variance

    v = Ltr::Optimize::CholeskyDecomposition.forward_substitute(@cholesky_lower, k_star)

    # Rounding error can push the variance slightly below zero, so it is floored below.
    predicted_variance = query_self_covariance - v.sum { |vi| vi * vi }

    predicted_variance = [predicted_variance, MIN_PREDICTED_VARIANCE].max

    [predicted_mean, predicted_variance * @output_std**2]
  end

  private

    def precompute_kernel_matrices!
      num_training_points = @training_inputs.length
      return if num_training_points == 0

      kernel_matrix = build_kernel_matrix_vectorized

      @cholesky_lower = Ltr::Optimize::CholeskyDecomposition.decompose(kernel_matrix)

      @output_mean = @training_outputs.sum.fdiv(num_training_points)
      variance = @training_outputs.sum { |output| (output - @output_mean)**2 }.fdiv(num_training_points)
      spread = Math.sqrt(variance)
      @output_std = (spread < MIN_OUTPUT_STD) ? 1.0 : spread
      @centered_outputs = @training_outputs.map { |output| (output - @output_mean) / @output_std }
      @alpha_coefficients = Ltr::Optimize::CholeskyDecomposition.solve(@cholesky_lower, @centered_outputs)
    end

    def build_kernel_matrix_vectorized
      inputs_array = Numo::DFloat.cast(@training_inputs)
      n = inputs_array.shape[0]

      # Uses |a - b|^2 = |a|^2 + |b|^2 - 2 a.b so all pairwise distances come from one matrix product.
      norms_sq = (inputs_array * inputs_array).sum(axis: 1)
      dot_products = inputs_array.dot(inputs_array.transpose)
      squared_distances = norms_sq.reshape(n, 1) + norms_sq.reshape(1, n) - 2 * dot_products

      kernel_values = @signal_variance * Numo::NMath.exp(-0.5 * squared_distances / (@lengthscale**2))

      kernel_matrix = Matrix.rows(kernel_values.to_a)
      n.times { |i| kernel_matrix[i, i] += @noise_variance }

      kernel_matrix
    end

    def rbf_kernel(point1, point2)
      diff = Numo::DFloat.cast(point1) - Numo::DFloat.cast(point2)
      squared_distance = (diff * diff).sum

      @signal_variance * Math.exp(-0.5 * squared_distance / (@lengthscale**2))
    end
end
