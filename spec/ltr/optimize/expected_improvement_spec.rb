# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Optimize::ExpectedImprovement do
  def gaussian_process_predicting(mean, variance, output_std: 1.0)
    instance_double(Ltr::Optimize::GaussianProcess, predict: [mean, variance], output_std: output_std)
  end

  def score(mean:, variance:, best: 1.0, exploration: 0.0, output_std: 1.0)
    described_class.score(gaussian_process_predicting(mean, variance, output_std: output_std), [0.5], best, exploration)
  end

  describe ".score" do
    it "asks the gaussian process to predict at the given unit vector" do
      process = gaussian_process_predicting(0.0, 1.0)

      described_class.score(process, [0.1, 0.9], 1.0, 0.0)

      expect(process).to have_received(:predict).with([0.1, 0.9])
    end

    it "equals std times the normal density at 0 when the mean sits on the threshold" do
      expect(score(mean: 0.95, variance: 4.0, best: 1.0, exploration: 0.05)).to be_within(1e-9).of(2.0 * 0.3989422804014327)
    end

    it "places the threshold at best minus exploration times output_std" do
      expect(score(mean: 0.0, variance: 1.0, best: 1.0, exploration: 0.5, output_std: 2.0)).to be_within(1e-9).of(0.3989422804014327)
    end

    it "matches the closed form for a mean one standard deviation below the threshold" do
      expect(score(mean: 0.0, variance: 1.0)).to be_within(1e-9).of(0.8413447460685429 + 0.24197072451914337)
    end

    it "is larger for a lower predicted mean" do
      expect(score(mean: 0.0, variance: 1.0)).to be > score(mean: 0.5, variance: 1.0)
    end

    it "is larger for a more uncertain prediction when the mean is above the threshold" do
      expect(score(mean: 2.0, variance: 4.0)).to be > score(mean: 2.0, variance: 1.0)
    end

    it "is never negative and about 0 when the mean is far above the threshold" do
      result = score(mean: 8.92, variance: 1.0)

      expect(result).to be >= 0.0
      expect(result).to be_within(1e-12).of(0.0)
    end

    it "clamps a negative raw sum to 0.0" do
      allow(described_class).to receive(:standard_normal_pdf).and_return(0.0)

      expect(score(mean: 3.0, variance: 1.0)).to eq(0.0)
    end

    it "favors the uncertain point over the confident point once exploration_parameter is large" do
      confident = { mean: 0.0, variance: 0.01 }
      uncertain = { mean: 0.9, variance: 1.0 }

      expect(score(**confident, exploration: 0.0)).to be > score(**uncertain, exploration: 0.0)
      expect(score(**uncertain, exploration: 0.9)).to be > score(**confident, exploration: 0.9)
    end
  end

  describe ".standard_normal_cdf" do
    it "is 0.5 at 0" do
      expect(described_class.standard_normal_cdf(0.0)).to eq(0.5)
    end

    it "is symmetric around 0" do
      expect(described_class.standard_normal_cdf(-1.0)).to be_within(1e-12).of(1.0 - described_class.standard_normal_cdf(1.0))
    end
  end
end
