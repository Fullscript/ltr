# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Optimize::GaussianProcess do
  let(:simple_training_inputs) { [[0.0], [0.5], [1.0]] }
  let(:simple_training_outputs) { [1.0, 0.5, 0.0] }
  let(:noise_variance) { 0.01 }
  let(:kernel_lengthscale) { 0.3 }
  let(:kernel_variance) { 1.0 }

  describe ".optimize_hyperparameters" do
    it "selects hyperparameters that maximize log marginal likelihood" do
      inputs = [[0.0], [0.2], [0.4], [0.6], [0.8], [1.0]]
      outputs = [1.0, 0.8, 0.6, 0.4, 0.2, 0.0]

      result = described_class.optimize_hyperparameters(
        inputs, outputs, noise_variance: 0.01
      )

      expect(result[:kernel_lengthscale]).to be >= 0.3,
        "Expected longer lengthscale for smooth data, got #{result[:kernel_lengthscale]}"
      expect(result[:log_marginal_likelihood].finite?).to be(true)

      gp_default = described_class.new(
        training_inputs: inputs,
        training_outputs: outputs,
        noise_variance: 0.01,
        kernel_lengthscale: 0.3,
        kernel_variance: 1.0
      )
      expect(result[:log_marginal_likelihood]).to be >= gp_default.log_marginal_likelihood
    end

    it "prefers shorter lengthscale for rapidly varying data" do
      inputs = (0..10).map { |i| [i / 10.0] }
      outputs = inputs.map { |x| Math.sin(x[0] * 10) }

      result = described_class.optimize_hyperparameters(
        inputs, outputs, noise_variance: 0.01
      )

      expect(result[:kernel_lengthscale]).to be <= 0.3
    end

    it "skips a candidate whose kernel matrix cannot be factorized" do
      inputs = [[0.0], [0.5], [1.0]]
      outputs = [1.0, 0.5, 0.0]

      result = described_class.optimize_hyperparameters(inputs, outputs, noise_variance: -0.9)

      expect(result[:kernel_variance]).to eq(2.0)
      expect(result[:log_marginal_likelihood].finite?).to be(true)
    end

    it "picks the same hyperparameters when the outputs are shifted or scaled" do
      inputs = [[0.0], [0.2], [0.4], [0.6], [0.8], [1.0]]
      outputs = [1.0, 0.8, 0.6, 0.4, 0.2, 0.0]

      original = described_class.optimize_hyperparameters(inputs, outputs, noise_variance: 0.1)
      shifted = described_class.optimize_hyperparameters(inputs, outputs.map { |y| y + 50.0 }, noise_variance: 0.1)
      scaled = described_class.optimize_hyperparameters(inputs, outputs.map { |y| y * 3.0 }, noise_variance: 0.1)

      expect(shifted.slice(:kernel_lengthscale, :kernel_variance)).to eq(original.slice(:kernel_lengthscale, :kernel_variance))
      expect(scaled.slice(:kernel_lengthscale, :kernel_variance)).to eq(original.slice(:kernel_lengthscale, :kernel_variance))
    end

    it "falls back to the default kernel when no candidate can be factorized" do
      result = described_class.optimize_hyperparameters([[0.0], [1.0]], [0.0, 1.0], noise_variance: -5.0)

      expect(result).to eq(
        { kernel_lengthscale: 0.3, kernel_variance: 1.0, log_marginal_likelihood: -Float::INFINITY }
      )
    end
  end

  describe "#initialize" do
    context "with valid parameters" do
      subject(:gaussian_process) do
        described_class.new(
          training_inputs: simple_training_inputs,
          training_outputs: simple_training_outputs,
          noise_variance: noise_variance,
          kernel_lengthscale: kernel_lengthscale,
          kernel_variance: kernel_variance
        )
      end

      it "reports the log marginal likelihood of the kernel matrix" do
        kernel_matrix = Matrix.build(3, 3) do |row, col|
          distance = simple_training_inputs[row][0] - simple_training_inputs[col][0]
          value = kernel_variance * Math.exp(-0.5 * distance**2 / kernel_lengthscale**2)
          (row == col) ? value + noise_variance : value
        end
        output_mean = simple_training_outputs.sum / simple_training_outputs.size.to_f
        output_std = Math.sqrt(simple_training_outputs.sum { |y| (y - output_mean)**2 } / simple_training_outputs.size)
        outputs = Vector.elements(simple_training_outputs.map { |y| (y - output_mean) / output_std })
        expected = -0.5 * outputs.inner_product(kernel_matrix.inverse * outputs) -
          0.5 * Math.log(kernel_matrix.determinant) - 1.5 * Math.log(2.0 * Math::PI)

        expect(gaussian_process.log_marginal_likelihood).to be_within(1e-9).of(expected)
      end
    end
  end

  describe "#log_marginal_likelihood" do
    it "returns a finite value for valid training data" do
      gp = described_class.new(
        training_inputs: [[0.0], [0.5], [1.0]],
        training_outputs: [1.0, 0.5, 0.0],
        noise_variance: 0.01,
        kernel_lengthscale: 0.3,
        kernel_variance: 1.0
      )

      lml = gp.log_marginal_likelihood
      expect(lml).to be_a(Float)
      expect(lml.finite?).to be(true)
      expect(lml).to be < 0
    end

    it "is higher for well-fitted hyperparameters" do
      inputs = [[0.0], [0.25], [0.5], [0.75], [1.0]]
      outputs = [1.0, 0.75, 0.5, 0.25, 0.0]

      gp_good = described_class.new(
        training_inputs: inputs,
        training_outputs: outputs,
        noise_variance: 0.01,
        kernel_lengthscale: 0.5,
        kernel_variance: 1.0
      )

      gp_bad = described_class.new(
        training_inputs: inputs,
        training_outputs: outputs,
        noise_variance: 0.01,
        kernel_lengthscale: 0.01,
        kernel_variance: 1.0
      )

      expect(gp_good.log_marginal_likelihood).to be > gp_bad.log_marginal_likelihood
    end
  end

  describe "#log_marginal_likelihood without training data" do
    it "is negative infinity" do
      gp = described_class.new(
        training_inputs: [],
        training_outputs: [],
        noise_variance: noise_variance,
        kernel_lengthscale: kernel_lengthscale,
        kernel_variance: kernel_variance
      )

      expect(gp.log_marginal_likelihood).to eq(-Float::INFINITY)
    end
  end

  describe "#predict" do
    subject(:gaussian_process) do
      described_class.new(
        training_inputs: simple_training_inputs,
        training_outputs: simple_training_outputs,
        noise_variance: noise_variance,
        kernel_lengthscale: kernel_lengthscale,
        kernel_variance: kernel_variance
      )
    end

    context "predicting at training points" do
      it "predicts close to training values with low variance" do
        simple_training_inputs.each_with_index do |input, index|
          predicted_mean, predicted_variance = gaussian_process.predict(input)
          expected_output = simple_training_outputs[index]

          expect(predicted_mean).to be_within(0.1).of(expected_output)

          expect(predicted_variance).to be > 0
          expect(predicted_variance).to be < 0.1
        end
      end
    end

    context "predicting at interpolation points" do
      it "predicts reasonable values between training points" do
        query_point = [0.25]
        predicted_mean, predicted_variance = gaussian_process.predict(query_point)

        expect(predicted_mean).to be_between(0.5, 1.0)

        expect(predicted_variance).to be > 0
      end
    end

    context "predicting at extrapolation points" do
      it "predicts with higher variance for points far from training data" do
        far_point = [2.0]
        predicted_mean, predicted_variance = gaussian_process.predict(far_point)

        expect(predicted_variance).to be > 0.1
        expect(predicted_mean).to be_a(Float)
      end
    end

    context "with multi-dimensional inputs" do
      subject(:gaussian_process) do
        described_class.new(
          training_inputs: multi_dim_inputs,
          training_outputs: multi_dim_outputs,
          noise_variance: noise_variance,
          kernel_lengthscale: kernel_lengthscale,
          kernel_variance: kernel_variance
        )
      end

      let(:multi_dim_inputs) { [[0.0, 0.0], [0.5, 0.5], [1.0, 1.0]] }
      let(:multi_dim_outputs) { [2.0, 1.0, 0.5] }

      it "handles multi-dimensional predictions" do
        query_point = [0.3, 0.7]
        predicted_mean, predicted_variance = gaussian_process.predict(query_point)

        expect(predicted_mean).to be_a(Float)
        expect(predicted_variance).to be > 0
      end
    end

    context "variance constraints" do
      it "ensures minimum variance for numerical stability" do
        gp_small_noise = described_class.new(
          training_inputs: simple_training_inputs,
          training_outputs: simple_training_outputs,
          noise_variance: 1e-15,
          kernel_lengthscale: kernel_lengthscale,
          kernel_variance: kernel_variance
        )

        _, predicted_variance = gp_small_noise.predict([0.0])

        expect(predicted_variance).to eq(described_class::MIN_PREDICTED_VARIANCE * gp_small_noise.output_std**2)
      end
    end
  end

  describe "standardized outputs" do
    def build(outputs, inputs: [[0.0], [0.5], [1.0]])
      described_class.new(
        training_inputs: inputs.first(outputs.size),
        training_outputs: outputs,
        noise_variance: noise_variance,
        kernel_lengthscale: kernel_lengthscale,
        kernel_variance: kernel_variance
      )
    end

    it "predicts the mean of the outputs far from every training point" do
      mean, = build([10.0, 20.0, 60.0]).predict([100.0])

      expect(mean).to be_within(1e-6).of(30.0)
    end

    it "matches the Float result when the outputs are Integers" do
      expect(build([1, 0, 3]).predict([0.25])).to eq(build([1.0, 0.0, 3.0]).predict([0.25]))
    end

    it "keeps the spread of Integer outputs instead of collapsing it to the floor" do
      gp = build([1, 0])

      expect(gp.output_std).to eq(0.5)
    end

    it "uses an output_std of 1.0 for one observation and predicts the observed value and prior variance far away" do
      gp = build([5.0])
      mean, variance = gp.predict([50.0])

      expect(gp.output_std).to eq(1.0)
      expect(mean).to eq(5.0)
      expect(variance).to be_within(1e-9).of(kernel_variance * 1.0)
    end

    it "uses an output_std of 1.0 when every output is equal and predicts the prior variance far away" do
      gp = build([2.0, 2.0, 2.0])
      mean, variance = gp.predict([50.0])

      expect(gp.output_std).to eq(1.0)
      expect(mean).to eq(2.0)
      expect(variance).to be_within(1e-9).of(kernel_variance * 1.0)
    end

    it "uses an output_std of 1.0 when the spread is below MIN_OUTPUT_STD" do
      expect(build([1.0, 1.0 + 1e-10]).output_std).to eq(1.0)
    end

    it "exposes the spread of the outputs as output_std" do
      expect(build([1.0, 3.0]).output_std).to eq(1.0)
    end
  end

  describe "hyperparameter effects" do
    let(:base_inputs) { [[0.0], [0.5], [1.0]] }
    let(:base_outputs) { [1.0, 0.5, 0.0] }

    context "lengthscale parameter" do
      it "affects prediction behavior differently for short vs long lengthscales" do
        gp_short = described_class.new(
          training_inputs: base_inputs,
          training_outputs: base_outputs,
          noise_variance: 0.01,
          kernel_lengthscale: 0.1,
          kernel_variance: 1.0
        )

        gp_long = described_class.new(
          training_inputs: base_inputs,
          training_outputs: base_outputs,
          noise_variance: 0.01,
          kernel_lengthscale: 1.0,
          kernel_variance: 1.0
        )

        far_query_point = [1.5]
        mean_short, variance_short = gp_short.predict(far_query_point)
        mean_long, variance_long = gp_long.predict(far_query_point)

        expect(variance_short).to be > 0
        expect(variance_long).to be > 0

        expect(mean_short).not_to eq(mean_long)
        expect(variance_short).not_to eq(variance_long)

        expect(variance_short).to be > variance_long
        expect(mean_short).to be > mean_long
      end
    end

    context "signal variance parameter" do
      it "affects prediction magnitude" do
        gp_low_signal = described_class.new(
          training_inputs: base_inputs,
          training_outputs: base_outputs,
          noise_variance: 0.01,
          kernel_lengthscale: 0.3,
          kernel_variance: 0.1
        )

        gp_high_signal = described_class.new(
          training_inputs: base_inputs,
          training_outputs: base_outputs,
          noise_variance: 0.01,
          kernel_lengthscale: 0.3,
          kernel_variance: 2.0
        )

        query_point = [1.5]
        _, variance_low = gp_low_signal.predict(query_point)
        _, variance_high = gp_high_signal.predict(query_point)

        expect(variance_high).to be > variance_low
      end
    end

    context "noise variance parameter" do
      it "affects uncertainty at training points" do
        gp_low_noise = described_class.new(
          training_inputs: base_inputs,
          training_outputs: base_outputs,
          noise_variance: 0.001,
          kernel_lengthscale: 0.3,
          kernel_variance: 1.0
        )

        gp_high_noise = described_class.new(
          training_inputs: base_inputs,
          training_outputs: base_outputs,
          noise_variance: 0.1,
          kernel_lengthscale: 0.3,
          kernel_variance: 1.0
        )

        training_point = base_inputs[0]
        _, variance_low_noise = gp_low_noise.predict(training_point)
        _, variance_high_noise = gp_high_noise.predict(training_point)

        expect(variance_high_noise).to be > variance_low_noise
      end
    end
  end

  describe "mathematical properties" do
    subject(:gaussian_process) do
      described_class.new(
        training_inputs: simple_training_inputs,
        training_outputs: simple_training_outputs,
        noise_variance: noise_variance,
        kernel_lengthscale: kernel_lengthscale,
        kernel_variance: kernel_variance
      )
    end

    def single_point_process(training_point)
      described_class.new(
        training_inputs: [training_point],
        training_outputs: [1.0],
        noise_variance: noise_variance,
        kernel_lengthscale: kernel_lengthscale,
        kernel_variance: kernel_variance
      )
    end

    it "predicts the one observed value everywhere when there is a single training point" do
      mean, = single_point_process([0.2]).predict([0.8])

      expect(mean).to be_within(1e-9).of(1.0)
    end

    it "predicts the prior variance far from the training data and less near it" do
      process = single_point_process([0.5])
      _, far_variance = process.predict([50.0])
      _, near_variance = process.predict([0.5])

      expect(far_variance).to be_within(1e-9).of(kernel_variance)
      expect(near_variance).to be < far_variance
    end
  end
end
