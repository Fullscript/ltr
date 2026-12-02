# frozen_string_literal: true

require "spec_helper"

RSpec.describe "optimization.bayesian_optimizer settings loaded from YAML" do
  let(:param_space) { { x: { min: 0.0, max: 1.0 } } }
  let(:objective) { ->(params) { (params[:x] - 0.25)**2 } }
  let(:run_options) { { param_space: param_space, objective: objective, n_init: 5, seed: 42 } }

  def load_config(bayesian_optimizer)
    config = {
      "model" => { "name" => "test_model", "type" => "xgboost", "hyperparameters" => { "learning_rate" => 0.1 } },
      "search_time_features" => ["feature1"],
      "training" => { "nthread" => 2, "modelling_dataset_path" => "modelling_dataset.csv", "s3_region" => "us-east-1" },
      "evaluation" => { "metrics" => ["ndcg"] },
      "optimization" => { "metric_to_optimize" => "ndcg", "iterations" => 50, "bayesian_optimizer" => bayesian_optimizer },
    }
    file = Tempfile.new(["config", ".yml"])
    file.write(config.to_yaml)
    file.rewind
    Ltr::ConfigLoader.new(base_config_path: file.path)
  end

  def optimizer_options(bayesian_optimizer)
    Ltr::Optimize::OptimizeHyperparameters.optimizer_options(load_config(bayesian_optimizer).config["optimization"])
  end

  def run(bayesian_optimizer)
    Ltr::Optimize::BayesianOptimizer.call(**run_options, **optimizer_options(bayesian_optimizer))
  end

  before { allow($stdout).to receive(:puts) }

  it "stops sooner with a smaller early_stopping_patience" do
    patient = run("early_stopping_patience" => 8)
    impatient = run("early_stopping_patience" => 1)

    expect(impatient[:iterations_run]).to be < patient[:iterations_run]
  end

  it "keeps running while early_stopping_threshold is tiny" do
    expect(run("early_stopping_threshold" => 1e-20)[:iterations_run]).to eq(50)
    expect(run("early_stopping_threshold" => 1e-4)[:iterations_run]).to be < 50
  end

  describe "optimize_hyperparameters_every" do
    before { allow(Ltr::Optimize::GaussianProcess).to receive(:optimize_hyperparameters).and_call_original }

    it "re-fits the kernel at that interval" do
      run("optimize_hyperparameters_every" => 5, "early_stopping_threshold" => 1e-20, "early_stopping_patience" => 100)

      expect(Ltr::Optimize::GaussianProcess).to have_received(:optimize_hyperparameters).exactly(10).times
    end

    it "turns the re-fit off at 0" do
      run("optimize_hyperparameters_every" => 0)

      expect(Ltr::Optimize::GaussianProcess).not_to have_received(:optimize_hyperparameters)
    end
  end

  {
    "local_refinement_fraction" => 0.5,
    "local_refinement_top_k" => 2,
    "local_refinement_radius_start" => 0.3,
    "local_refinement_radius_end" => 0.05,
  }.each do |key, value|
    it "gives the candidate selector #{key}" do
      allow(Ltr::Optimize::CandidateSelector).to receive(:new).and_call_original

      run(key => value)

      expect(Ltr::Optimize::CandidateSelector).to have_received(:new)
        .with(search_space: anything, config: hash_including(key.to_sym => value))
    end
  end

  [0.0, 0.5].each do |fraction|
    it "perturbs local candidates only when local_refinement_fraction is above 0 (#{fraction})" do
      options = optimizer_options("local_refinement_fraction" => fraction, "candidates_per_iteration" => 20)
      selector = Ltr::Optimize::CandidateSelector.new(
        search_space: Ltr::Optimize::SearchSpace.new(param_space, random_seed: 1),
        config: Ltr::Optimize::BayesianOptimizer::DEFAULT_CONFIG.merge(options, seed: 1967)
      )
      allow(selector).to receive(:perturb_unit_vector).and_call_original
      gp = Ltr::Optimize::GaussianProcess.new(training_inputs: [[0.5]], training_outputs: [1.0], noise_variance: 0.1, kernel_lengthscale: 0.3, kernel_variance: 1.0)

      selector.select_next_point(gp, 1.0, 1, [])

      expect(selector).to have_received(:perturb_unit_vector).exactly(fraction.zero? ? 0 : 10).times
    end
  end

  {
    "kernel_lengthscale" => 0.7,
    "kernel_variance" => 2.5,
  }.each do |key, value|
    it "uses #{key} as the kernel of every Gaussian process when optimize_hyperparameters_every is 0" do
      allow(Ltr::Optimize::GaussianProcess).to receive(:new).and_call_original

      run(key => value, "optimize_hyperparameters_every" => 0)

      expect(Ltr::Optimize::GaussianProcess).to have_received(:new).at_least(:once).with(hash_including(key.to_sym => value))
    end
  end

  {
    "early_stopping_patience" => [0, -1, 1.5, nil, "3"],
    "early_stopping_threshold" => [-1e-4, nil, "0.1"],
    "optimize_hyperparameters_every" => [-1, 1.5, nil, "10"],
    "local_refinement_fraction" => [-0.1, 1.0, nil, "0.2"],
    "local_refinement_top_k" => [0, -1, 1.5, nil, "5"],
    "local_refinement_radius_start" => [-0.1, nil, "0.2"],
    "local_refinement_radius_end" => [-0.1, nil, "0.02"],
    "kernel_lengthscale" => [0, -0.3, nil, "0.3"],
    "kernel_variance" => [0, -1.0, nil, "1.0"],
  }.each do |key, bad_values|
    bad_values.each do |value|
      it "raises at config load when #{key} is #{value.inspect}" do
        expect { load_config(key => value) }.to raise_error(Ltr::ConfigurationError, /#{key} must be/)
      end
    end
  end
end
