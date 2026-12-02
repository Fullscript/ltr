# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Optimize::CandidateSelector do
  let(:param_space) do
    {
      learning_rate: { min: 0.01, max: 0.5 },
      max_depth: { min: 1, max: 10 },
      n_estimators: { min: 1, max: 20 },
    }
  end
  let(:config) { Ltr::Optimize::BayesianOptimizer::DEFAULT_CONFIG.merge(iterations: 10, seed: 1967) }
  let(:search_space) { Ltr::Optimize::SearchSpace.new(param_space, random_seed: config[:seed]) }
  let(:selector) { described_class.new(search_space: search_space, config: config) }

  describe "#exploration_parameter_for_iteration" do
    it "starts at ei_xi on the first iteration" do
      expect(selector.exploration_parameter_for_iteration(0)).to eq(0.5)
    end

    it "decays to zero by the final iteration" do
      expect(selector.exploration_parameter_for_iteration(10)).to eq(0.0)
    end

    it "linearly interpolates at the midpoint" do
      expect(selector.exploration_parameter_for_iteration(5)).to be_within(1e-10).of(0.25)
    end
  end

  describe "#select_next_point" do
    let(:param_space) { { depth: { min: 1, max: 3 } } }
    let(:gaussian_process) do
      Ltr::Optimize::GaussianProcess.new(
        training_inputs: [[0.5]],
        training_outputs: [1.0],
        noise_variance: config[:noise_variance],
        kernel_lengthscale: 0.3,
        kernel_variance: 1.0
      )
    end
    let(:all_points) { [1, 2, 3].map { |depth| { depth: depth } } }

    it "returns nil when every sampled candidate was already evaluated" do
      expect(selector.select_next_point(gaussian_process, 1.0, 0, all_points)).to be_nil
    end

    it "returns the one point that was not evaluated" do
      parameters, = selector.select_next_point(gaussian_process, 1.0, 0, all_points - [{ depth: 2 }])

      expect(parameters).to eq({ depth: 2 })
    end

    it "can return any point when none was evaluated" do
      parameters, = selector.select_next_point(gaussian_process, 1.0, 0, [])

      expect(all_points).to include(parameters)
    end
  end

  describe "#select_next_point with shifted objective values" do
    let(:param_space) { { learning_rate: { min: 0.01, max: 0.5 } } }
    let(:config) do
      Ltr::Optimize::BayesianOptimizer::DEFAULT_CONFIG.merge(iterations: 10, seed: 1967, candidates_per_iteration: 200)
    end
    let(:unit_vectors) { [[0.1], [0.5], [0.9]] }
    let(:objective_values) { [0.4, 0.2, 0.6] }

    def pick_with(offset: 0.0, scale: 1.0)
      outputs = objective_values.map { |value| value * scale + offset }
      gaussian_process = Ltr::Optimize::GaussianProcess.new(
        training_inputs: unit_vectors, training_outputs: outputs,
        noise_variance: config[:noise_variance], kernel_lengthscale: 0.3, kernel_variance: 1.0
      )
      selector = described_class.new(
        search_space: Ltr::Optimize::SearchSpace.new(param_space, random_seed: config[:seed]), config: config
      )
      selector.select_next_point(gaussian_process, outputs.min, 0, []).first
    end

    it "picks the same candidate when every observed value is shifted by a constant" do
      expect(pick_with(offset: 100.0)).to eq(pick_with)
    end

    it "picks the same candidate when every observed value is multiplied by a constant" do
      expect(pick_with(scale: 10.0)).to eq(pick_with)
    end
  end
end
