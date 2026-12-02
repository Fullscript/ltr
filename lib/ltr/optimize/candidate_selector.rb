# frozen_string_literal: true

# Picks the next point to try by scoring random and local candidates with expected improvement.

class Ltr::Optimize::CandidateSelector
  def initialize(search_space:, config:)
    @search_space = search_space
    @config = config
  end

  # Returns `[parameters, expected_improvement]` for the best candidate, or `nil` when every sampled candidate was already evaluated.
  # `evaluated_parameters` lists the parameter hashes that were tried before. Those candidates are never returned.
  # `candidates_per_iteration` candidates are scored. `local_refinement_fraction` of them are local.
  # Local candidates are small random changes to the global candidates with the highest expected improvement.
  # At most `local_refinement_top_k` global candidates are used.
  def select_next_point(gaussian_process, current_best_value, iteration_number, evaluated_parameters)
    seen = evaluated_parameters.to_set
    xi = exploration_parameter_for_iteration(iteration_number)

    total = config[:candidates_per_iteration]
    n_local = (total * config[:local_refinement_fraction]).to_i
    n_global = total - n_local

    best_candidate_from_global_and_local_search(
      gaussian_process, n_global, n_local, iteration_number, current_best_value, xi, seen
    )
  end

  # Returns the exploration weight for the iteration. It falls in a straight line from `ei_xi` at iteration 0.
  # It would reach zero at iteration `iterations`, which never runs, so the last iteration still gets a small weight.
  def exploration_parameter_for_iteration(iteration_number)
    config[:ei_xi] * (1.0 - iteration_number.to_f / config[:iterations])
  end

  private

    attr_reader :search_space, :config

    def best_candidate_from_global_and_local_search(gaussian_process, n_global, n_local, iteration_number, current_best_value, xi, seen)
      global_candidates, global_unit_vectors, global_scores =
        generate_and_score_global_candidates(gaussian_process, n_global, current_best_value, xi)

      return best_unseen_candidate(global_candidates, global_scores, seen) if n_local.zero?

      local_candidates, local_scores = generate_and_score_local_candidates(
        global_unit_vectors, global_scores, gaussian_process, iteration_number, n_local, current_best_value, xi
      )

      best_unseen_candidate(global_candidates + local_candidates, global_scores + local_scores, seen)
    end

    def best_unseen_candidate(candidates, scores, seen)
      best_idx = scores.each_index.reject { |i| seen.include?(candidates[i]) }.max_by { |i| scores[i] }
      best_idx && [candidates[best_idx], scores[best_idx]]
    end

    def generate_and_score_global_candidates(gaussian_process, n_global, current_best_value, xi)
      candidates = Array.new(n_global) { search_space.random_point }
      unit_vectors = candidates.map { |params| search_space.to_unit_vector(params) }
      scores = unit_vectors.map { |uv| Ltr::Optimize::ExpectedImprovement.score(gaussian_process, uv, current_best_value, xi) }
      [candidates, unit_vectors, scores]
    end

    def generate_and_score_local_candidates(global_unit_vectors, global_scores, gaussian_process, iteration_number, n_local, current_best_value, xi)
      effective_top_k = [config[:local_refinement_top_k], n_local, global_unit_vectors.length].min
      top_indices = global_scores.each_with_index.sort_by { |score, _| -score }.first(effective_top_k).map(&:last)
      top_unit_vectors = top_indices.map { |i| global_unit_vectors[i] }

      radius = local_refinement_radius(iteration_number)
      candidates_per_center, remainder = n_local.divmod(effective_top_k)

      local_unit_vectors = top_unit_vectors.flat_map.with_index do |center, i|
        count = candidates_per_center + ((i < remainder) ? 1 : 0)
        Array.new(count) { perturb_unit_vector(center, radius) }
      end

      local_candidates = local_unit_vectors.map { |uv| search_space.from_unit_vector(uv) }
      local_scores = local_unit_vectors.map { |uv| Ltr::Optimize::ExpectedImprovement.score(gaussian_process, uv, current_best_value, xi) }

      [local_candidates, local_scores]
    end

    def local_refinement_radius(iteration_number)
      r_start = config[:local_refinement_radius_start]
      r_end = config[:local_refinement_radius_end]
      progress = iteration_number.to_f / [config[:iterations] - 1, 1].max
      r_start + (r_end - r_start) * progress
    end

    def perturb_unit_vector(center, radius)
      center.map { |v| (v + perturbation_rng.rand(-radius..radius)).clamp(0.0, 1.0) }
    end

    def perturbation_rng
      @perturbation_rng ||= Random.new(config[:seed] + 1)
    end
end
