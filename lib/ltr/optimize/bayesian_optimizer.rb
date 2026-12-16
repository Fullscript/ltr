# frozen_string_literal: true

# Finds the best hyperparameters by fitting a Gaussian process and picking points with expected improvement.

class Ltr::Optimize::BayesianOptimizer
  extend Ltr::Callable

  class RejectedTrial < StandardError; end

  DEFAULT_CONFIG = {
    candidates_per_iteration: 1000,
    noise_variance: 0.1,
    kernel_lengthscale: 0.3,
    kernel_variance: 1.0,
    ei_xi: 0.5,
    early_stopping_patience: 10,
    early_stopping_threshold: 1e-4,
    local_refinement_fraction: 0.2,
    local_refinement_top_k: 5,
    local_refinement_radius_start: 0.2,
    local_refinement_radius_end: 0.02,
    optimize_hyperparameters_every: 10,
  }.freeze

  # Raises `Ltr::ConfigurationError` for the first option with the wrong type or a value out of range. The message names the rule.
  # `options` override the keys in `DEFAULT_CONFIG`.
  def self.validate!(options)
    config = DEFAULT_CONFIG.merge(options)
    {
      iterations: 0,
      n_init: 1,
      candidates_per_iteration: 1,
      early_stopping_patience: 1,
      local_refinement_top_k: 1,
      optimize_hyperparameters_every: 0,
    }.each do |key, minimum|
      raise Ltr::ConfigurationError, "#{key} must be an integer of at least #{minimum}" unless config[key].is_a?(Integer) && config[key] >= minimum
    end
    %i[noise_variance ei_xi early_stopping_threshold local_refinement_radius_start local_refinement_radius_end].each do |key|
      raise Ltr::ConfigurationError, "#{key} must be a number of at least 0" unless config[key].is_a?(Numeric) && config[key] >= 0
    end
    %i[kernel_lengthscale kernel_variance].each do |key|
      raise Ltr::ConfigurationError, "#{key} must be a number above 0" unless config[key].is_a?(Numeric) && config[key] > 0
    end
    unless config[:local_refinement_fraction].is_a?(Numeric) && (0...1).cover?(config[:local_refinement_fraction])
      raise Ltr::ConfigurationError, "local_refinement_fraction must be at least 0 and below 1"
    end
  end

  # `objective` takes a parameters hash and returns the number to minimize.
  # It may raise `RejectedTrial` for parameters that cannot be scored.
  # The optimizer then logs a warning, records a nil value in `:history`, and does not count the trial as a low-improvement iteration.
  # `options` must include `iterations`, `n_init` and `seed`. They also override the keys in `DEFAULT_CONFIG`.
  # See `validate!` for the checks. `seed` must be an integer.
  def initialize(objective:, param_space:, **options)
    self.class.validate!(options)
    raise Ltr::ConfigurationError, "seed must be an integer. It comes from the top-level seed key" unless options[:seed].is_a?(Integer)
    @objective = objective
    @param_space = param_space
    @config = DEFAULT_CONFIG.merge(options)
  end

  # Runs `n_init` distinct Latin hypercube points, then up to `iterations` search iterations.
  # Until there is a valid score, the search samples random points because the Gaussian process needs training data.
  # It stops early after `early_stopping_patience` consecutive scored iterations with very small expected improvement.
  # It also stops when every point sampled for an iteration was already tried.
  # Returns `:best_parameters`, `:best_value`, `:history` and `:iterations_run`. Raises if no trial has a score.
  # `:history` includes rejected trials with a nil value. `:iterations_run` excludes initial sampling.
  def call
    setup_optimization
    run_initial_sampling
    run_bayesian_iterations
    return_final_results
  end

  private

    attr_reader :objective, :param_space, :config
    attr_reader :search_space, :candidate_selector, :unit_vectors, :objective_values, :tried_parameters, :evaluation_history

    def setup_optimization
      @search_space = Ltr::Optimize::SearchSpace.new(param_space, random_seed: config[:seed])
      @candidate_selector = Ltr::Optimize::CandidateSelector.new(search_space: search_space, config: config)
      @unit_vectors = []
      @objective_values = []
      @tried_parameters = Set.new
      @evaluation_history = []

      logger.info("Starting Bayesian optimization with #{config[:iterations]} iterations and #{config[:n_init]} initial random points...")
    end

    def run_initial_sampling
      logger.info("Starting Latin Hypercube initial sampling...")
      initial_points = search_space.latin_hypercube_sample(config[:n_init]).uniq
      @initial_evaluation_count = initial_points.size
      initial_points.each_with_index do |parameters, i|
        label = "LHS init #{i + 1}/#{initial_points.size}"
        value = evaluate_trial(parameters, label)
        next if value.nil?

        logger.info("#{label}: value = #{value.round(4)}, parameters = #{parameters}")
      end
      logger.info("Initial sampling completed")
    end

    def evaluate_trial(parameters, label)
      value = objective_value(parameters, label)
      tried_parameters << parameters
      evaluation_history << { parameters: parameters, value: value }
      unless value.nil?
        unit_vectors << search_space.to_unit_vector(parameters)
        objective_values << value.to_f
      end
      value
    end

    def objective_value(parameters, label)
      objective.call(parameters)
    rescue RejectedTrial => error
      logger.warn("#{label}: rejected parameters = #{parameters}: #{error.message}")
      nil
    end

    def run_bayesian_iterations
      logger.info("Starting Bayesian optimization iterations...")
      stale_iterations = 0

      config[:iterations].times do |iteration_number|
        low_improvement = run_bayesian_iteration(iteration_number)
        if low_improvement.nil?
          logger.info("Stopping: every sampled candidate point was already tried")
          break
        end

        next if low_improvement == :rejected

        if low_improvement
          stale_iterations += 1
          if stale_iterations >= config[:early_stopping_patience]
            logger.info("Early stopping: max EI below relative threshold for #{stale_iterations} consecutive iterations")
            break
          end
        else
          stale_iterations = 0
        end
      end

      logger.info("Bayesian optimization iterations completed")
    end

    def run_bayesian_iteration(iteration_number)
      parameters, max_ei = next_point(iteration_number)
      return if parameters.nil?

      label = "Iteration #{iteration_number + 1}/#{config[:iterations]}"
      value = evaluate_trial(parameters, label)
      return :rejected if value.nil?

      log_iteration_result(label, parameters, value, max_ei)
      !max_ei.nil? && below_early_stopping_threshold?(max_ei)
    end

    def next_point(iteration_number)
      return [random_untried_point, nil] if objective_values.empty?

      maybe_optimize_hyperparameters(iteration_number)
      candidate_selector.select_next_point(
        build_gaussian_process, objective_values.min, iteration_number, tried_parameters
      )
    end

    def random_untried_point
      config[:candidates_per_iteration].times do
        parameters = search_space.random_point
        return parameters unless tried_parameters.include?(parameters)
      end
      nil
    end

    def maybe_optimize_hyperparameters(iteration_number)
      interval = config[:optimize_hyperparameters_every]
      return if interval.zero?
      return unless iteration_number % interval == 0

      result = Ltr::Optimize::GaussianProcess.optimize_hyperparameters(
        unit_vectors, objective_values, noise_variance: config[:noise_variance]
      )

      @learned_lengthscale = result[:kernel_lengthscale]
      @learned_signal_variance = result[:kernel_variance]

      logger.info("Hyperparameter optimization: lengthscale=#{@learned_lengthscale}, signal_variance=#{@learned_signal_variance}, LML=#{result.fetch(:log_marginal_likelihood).round(4)}")
    end

    def build_gaussian_process
      Ltr::Optimize::GaussianProcess.new(
        training_inputs: unit_vectors,
        training_outputs: objective_values,
        noise_variance: config[:noise_variance],
        kernel_lengthscale: @learned_lengthscale || config[:kernel_lengthscale],
        kernel_variance: @learned_signal_variance || config[:kernel_variance]
      )
    end

    def log_iteration_result(label, parameters, value, max_ei)
      previous_best_value = objective_values[0...-1].min || Float::INFINITY
      status = (value < previous_best_value) ? " (NEW BEST!)" : ""
      ei = max_ei&.round(6) || "n/a"
      logger.info("#{label}: value = #{value.round(4)}, EI = #{ei}, parameters = #{parameters}#{status}")
    end

    def below_early_stopping_threshold?(max_ei)
      objective_range = objective_values.max - objective_values.min
      return false if objective_range <= 0.0

      max_ei < config[:early_stopping_threshold] * objective_range
    end

    def return_final_results
      best = evaluation_history.reject { |trial| trial[:value].nil? }.min_by { |trial| trial[:value].to_f }
      raise "No valid hyperparameter trials remained after Bayesian optimization" unless best

      best_parameters = best.fetch(:parameters)
      best_value = best.fetch(:value).to_f
      total_evaluations = evaluation_history.length
      iterations_run = total_evaluations - @initial_evaluation_count

      logger.info("Bayesian optimization complete!")
      logger.info("Final best value: #{best_value.round(4)}")
      logger.info("Final best parameters: #{best_parameters}")
      logger.info("Total evaluations: #{total_evaluations} (#{iterations_run}/#{config[:iterations]} iterations)")

      {
        best_parameters: best_parameters,
        best_value: best_value,
        history: evaluation_history,
        iterations_run: iterations_run,
      }
    end

    def logger
      Ltr.config.logger
    end
end
