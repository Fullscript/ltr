# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Optimize::BayesianOptimizer do
  let(:param_space) do
    {
      learning_rate: { min: 0.01, max: 0.5 },
      max_depth: { min: 1, max: 10 },
      n_estimators: { min: 1, max: 20 },
    }
  end

  let(:objective_function) do
    ->(params) { -(params[:learning_rate] * params[:max_depth] * params[:n_estimators]) }
  end

  describe "options" do
    it "has defaults only for the options a host can set" do
      expect(described_class::DEFAULT_CONFIG.keys).to eq(
        %i[
          candidates_per_iteration noise_variance kernel_lengthscale kernel_variance ei_xi early_stopping_patience early_stopping_threshold
          local_refinement_fraction local_refinement_top_k local_refinement_radius_start local_refinement_radius_end optimize_hyperparameters_every
        ]
      )
    end
  end

  describe "#call when a trial is rejected" do
    before do
      allow($stdout).to receive(:puts)
      allow(Ltr.config.logger).to receive(:warn)
    end

    it "does not reset the count of consecutive low-improvement iterations" do
      calls = 0
      objective = lambda do |params|
        calls += 1
        raise described_class::RejectedTrial, "bad booster" if calls == 4

        -(params[:learning_rate] * params[:max_depth] * params[:n_estimators])
      end

      result = described_class.call(
        param_space: param_space, objective: objective, iterations: 10, n_init: 2, seed: 1967,
        early_stopping_patience: 2, early_stopping_threshold: 1e9
      )

      expect(result[:iterations_run]).to eq(3)
      expect(result[:history].size).to eq(5)
    end
  end

  describe "#call with a space that has few possible points" do
    before { allow($stdout).to receive(:puts) }

    [1, 1967].each do |seed|
      it "never evaluates the same parameters twice (seed #{seed})" do
        calls = []
        result = described_class.call(
          param_space: { depth: { min: 1, max: 3 } },
          objective: ->(params) {
            calls << params.dup
            -params[:depth].to_f
          },
          iterations: 15,
          n_init: 3,
          seed: seed
        )

        expect(calls.uniq.size).to eq(calls.size)
        expect(result[:history].size).to be <= 3
        expect(result[:best_parameters]).to eq({ depth: 3 })
      end
    end

    it "trains once per distinct point when n_init is larger than the space" do
      calls = []
      result = described_class.call(
        param_space: { depth: { min: 1, max: 3 } },
        objective: ->(params) {
          calls << params.dup
          -params[:depth].to_f
        },
        iterations: 15,
        n_init: 10,
        seed: 1967
      )

      expect(calls.size).to eq(3)
      expect(result[:iterations_run]).to eq(0)
    end

    def build(**options)
      described_class.new(param_space: param_space, objective: objective_function, iterations: 5, n_init: 3, seed: 1967, **options)
    end

    it "raises ConfigurationError when n_init is below 1" do
      expect { build(n_init: 0) }.to raise_error(Ltr::ConfigurationError, /n_init must be an integer of at least 1/)
    end

    it "raises ConfigurationError when n_init is nil or not an integer" do
      expect { build(n_init: nil) }.to raise_error(Ltr::ConfigurationError, /n_init must be an integer of at least 1/)
      expect { build(n_init: 1.5) }.to raise_error(Ltr::ConfigurationError, /n_init must be an integer of at least 1/)
    end

    {
      iterations: [-1, nil, 2.5, "5"],
      noise_variance: [-0.1, nil, "0.1"],
      ei_xi: [-0.5, nil, "0.5"],
      seed: [nil, 1.5, "1967"],
    }.each do |key, bad_values|
      bad_values.each do |value|
        it "raises ConfigurationError when #{key} is #{value.inspect}" do
          expect { build(key => value) }.to raise_error(Ltr::ConfigurationError, /#{key} must be/)
        end
      end
    end

    it "names the top-level seed key when seed is blank" do
      expect { build(seed: nil) }.to raise_error(Ltr::ConfigurationError, /seed must be an integer\. It comes from the top-level seed key/)
    end

    it "accepts zero iterations, noise_variance and ei_xi" do
      expect { build(iterations: 0, noise_variance: 0, ei_xi: 0) }.not_to raise_error
    end

    it "accepts n_init of 1" do
      expect { build(n_init: 1) }.not_to raise_error
    end

    it "raises ConfigurationError when candidates_per_iteration is below 1 or not an integer" do
      [0, nil, 2.5].each do |value|
        expect { build(candidates_per_iteration: value) }
          .to raise_error(Ltr::ConfigurationError, /candidates_per_iteration must be an integer of at least 1/)
      end
    end
  end

  describe "#call" do
    before do
      allow($stdout).to receive(:puts)
    end

    context "basic functionality" do
      it "returns a hash with best_parameters, best_value, and history" do
        result = described_class.call(
          param_space: param_space,
          objective: objective_function,
          iterations: 5,
          n_init: 3,
          seed: 1967
        )

        expect(result).to be_a(Hash)
        expect(result).to have_key(:best_parameters)
        expect(result).to have_key(:best_value)
        expect(result).to have_key(:history)

        expect(result[:best_parameters]).to be_a(Hash)
        expect(result[:best_parameters]).to have_key(:learning_rate)
        expect(result[:best_parameters]).to have_key(:max_depth)
        expect(result[:best_parameters]).to have_key(:n_estimators)

        expect(result[:best_value]).to be_a(Numeric)
        expect(result[:history]).to be_an(Array)
        expect(result[:history].length).to eq(8)
      end

      it "respects parameter bounds" do
        result = described_class.call(
          param_space: param_space,
          objective: objective_function,
          iterations: 10,
          n_init: 5,
          seed: 1967
        )

        best_params = result[:best_parameters]
        expect(best_params[:learning_rate]).to be_between(0.01, 0.5)
        expect(best_params[:max_depth]).to be_between(1, 10)
        expect(best_params[:n_estimators]).to be_between(1, 20)

        expect(best_params[:max_depth]).to be_an(Integer)
        expect(best_params[:n_estimators]).to be_an(Integer)
      end

      it "performs better than random search" do
        bayesian_scores = []
        random_scores = []

        5.times do |trial|
          bayesian_result = described_class.call(
            param_space: param_space,
            objective: objective_function,
            iterations: 10,
            n_init: 5,
            seed: trial
          )
          bayesian_scores << bayesian_result[:best_value]

          search_space = Ltr::Optimize::SearchSpace.new(param_space, random_seed: trial)
          random_best = Float::INFINITY

          15.times do
            params = search_space.random_point
            value = objective_function.call(params)
            random_best = value if value < random_best
          end
          random_scores << random_best
        end

        avg_bayesian = bayesian_scores.sum / bayesian_scores.length
        avg_random = random_scores.sum / random_scores.length
        expect(avg_bayesian).to be < avg_random

        bayes_better_count = bayesian_scores.zip(random_scores).count { |bayes, random| bayes < random }
        expect(bayes_better_count).to be >= 3
      end
    end

    context "with deterministic seed" do
      it "produces reproducible results" do
        options = {
          param_space: param_space,
          objective: objective_function,
          iterations: 10,
          n_init: 5,
          seed: 1967,
        }

        result1 = described_class.call(**options)
        result2 = described_class.call(**options)

        expect(result1[:best_parameters]).to eq(result2[:best_parameters])
        expect(result1[:best_value]).to eq(result2[:best_value])
        expect(result1[:history]).to eq(result2[:history])
      end
    end

    context "with early stopping" do
      it "stops early when EI is consistently below threshold" do
        simple_space = { x: { min: 0.0, max: 1.0 } }
        quadratic = ->(params) { (params[:x] - 0.25)**2 }

        result = described_class.call(
          param_space: simple_space,
          objective: quadratic,
          iterations: 50,
          n_init: 5,
          seed: 42
        )

        expect(result[:iterations_run]).to be < 50,
          "Expected early stopping but ran all #{result[:iterations_run]} iterations"
        expect(result[:history].length).to be < 55
      end

      it "applies threshold relative to objective range (scale-invariant)" do
        simple_space = { x: { min: 0.0, max: 1.0 } }
        quadratic = ->(params) { (params[:x] - 0.25)**2 }
        scaled_quadratic = ->(params) { 10_000 * (params[:x] - 0.25)**2 }

        shared_options = {
          param_space: simple_space,
          iterations: 50,
          n_init: 5,
          seed: 42,
        }

        small_result = described_class.call(objective: quadratic, **shared_options)
        large_result = described_class.call(objective: scaled_quadratic, **shared_options)

        expect(small_result[:iterations_run]).to be < 50
        expect(large_result[:iterations_run]).to be < 50
      end
    end

    context "with hyperparameter learning" do
      it "learns kernel hyperparameters at iteration 0 and every 10 iterations" do
        allow(Ltr::Optimize::GaussianProcess).to receive(:optimize_hyperparameters).and_call_original

        described_class.call(
          param_space: param_space,
          objective: objective_function,
          iterations: 11,
          n_init: 5,
          seed: 1967
        )

        expect(Ltr::Optimize::GaussianProcess).to have_received(:optimize_hyperparameters).twice
      end
    end
  end
end
