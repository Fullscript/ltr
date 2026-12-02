# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Optimize::SearchSpace do
  describe "#initialize" do
    let(:param_space) do
      {
        learning_rate: { min: 0.01, max: 0.3 },
        num_leaves: { min: 10, max: 100 },
        max_depth: { min: 3, max: 10 },
      }
    end

    context "with random seed" do
      it "produces deterministic results with same seed" do
        search_space1 = described_class.new(param_space, random_seed: 42)
        search_space2 = described_class.new(param_space, random_seed: 42)

        point1 = search_space1.random_point
        point2 = search_space2.random_point

        expect(point1).to eq(point2)
      end
    end
  end

  describe "#random_point" do
    subject(:search_space) { described_class.new(param_space) }

    let(:param_space) do
      {
        learning_rate: { min: 0.01, max: 0.3 },
        num_leaves: { min: 10, max: 100 },
        max_depth: { min: 3, max: 10 },
      }
    end

    it "returns a hash with all parameter names" do
      point = search_space.random_point
      expect(point.keys).to contain_exactly(:learning_rate, :num_leaves, :max_depth)
    end

    it "generates values within specified ranges" do
      point = search_space.random_point

      expect(point[:learning_rate]).to be_between(0.01, 0.3)
      expect(point[:num_leaves]).to be_between(10, 100)
      expect(point[:max_depth]).to be_between(3, 10)
    end

    it "generates integer values for integer parameters" do
      point = search_space.random_point

      expect(point[:num_leaves]).to be_a(Integer)
      expect(point[:max_depth]).to be_a(Integer)
    end

    it "generates float values for float parameters" do
      point = search_space.random_point

      expect(point[:learning_rate]).to be_a(Float)
    end

    it "generates different points on successive calls" do
      points = 5.times.map { search_space.random_point }
      expect(points.uniq.size).to eq(5)
    end

    it "spreads log-scaled integers evenly in log space" do
      space = described_class.new({ n_estimators: { min: 10, max: 1000 } }, random_seed: 1)
      values = Array.new(2000) { space.random_point[:n_estimators] }

      expect(values.sort[values.size / 2]).to be_between(70, 140)
      expect(values).to all(be_between(10, 1000))
    end
  end

  describe "#to_unit_vector" do
    subject(:search_space) { described_class.new(param_space) }

    let(:param_space) do
      {
        param_a: { min: 0.0, max: 10.0 },
        param_b: { min: -5, max: 5 },
      }
    end

    it "converts parameter values to unit vector" do
      parameter_values = { param_a: 5.0, param_b: 0 }
      unit_vector = search_space.to_unit_vector(parameter_values)

      expect(unit_vector).to eq([0.5, 0.5])
    end

    it "maintains order of parameters" do
      parameter_values = { param_a: 2.5, param_b: 2.5 }
      unit_vector = search_space.to_unit_vector(parameter_values)

      expect(unit_vector.length).to eq(2)
      expect(unit_vector[0]).to eq(0.25)
      expect(unit_vector[1]).to eq(0.75)
    end
  end

  describe "#from_unit_vector" do
    subject(:search_space) { described_class.new(param_space) }

    let(:param_space) do
      {
        float_param: { min: 0.0, max: 10.0 },
        int_param: { min: -5, max: 5 },
      }
    end

    it "converts unit vector back to parameter values" do
      unit_vector = [0.5, 0.5]
      parameter_values = search_space.from_unit_vector(unit_vector)

      expect(parameter_values[:float_param]).to eq(5.0)
      expect(parameter_values[:int_param]).to eq(0)
    end

    it "handles unit vector of zeros" do
      unit_vector = [0.0, 0.0]
      parameter_values = search_space.from_unit_vector(unit_vector)

      expect(parameter_values[:float_param]).to eq(0.0)
      expect(parameter_values[:int_param]).to eq(-5)
    end

    it "handles unit vector of ones" do
      unit_vector = [1.0, 1.0]
      parameter_values = search_space.from_unit_vector(unit_vector)

      expect(parameter_values[:float_param]).to eq(10.0)
      expect(parameter_values[:int_param]).to eq(5)
    end

    it "returns integers for integer parameters" do
      unit_vector = [0.7, 0.3]
      parameter_values = search_space.from_unit_vector(unit_vector)

      expect(parameter_values[:int_param]).to be_a(Integer)
    end
  end

  describe "bidirectional conversion" do
    subject(:search_space) { described_class.new(param_space) }

    let(:param_space) do
      {
        learning_rate: { min: 0.01, max: 0.3 },
        num_leaves: { min: 10, max: 100 },
        regularization: { min: -1.0, max: 1.0 },
      }
    end

    it "maintains consistency for round-trip conversion" do
      original_params = { learning_rate: 0.15, num_leaves: 50, regularization: 0.5 }

      unit_vector = search_space.to_unit_vector(original_params)
      converted_params = search_space.from_unit_vector(unit_vector)

      expect(converted_params[:learning_rate]).to be_within(0.001).of(original_params[:learning_rate])
      expect(converted_params[:num_leaves]).to eq(original_params[:num_leaves])
      expect(converted_params[:regularization]).to be_within(0.001).of(original_params[:regularization])
    end
  end

  describe "#latin_hypercube_sample" do
    let(:param_space) do
      {
        learning_rate: { min: 0.01, max: 0.3 },
        num_leaves: { min: 10, max: 100 },
        max_depth: { min: 3, max: 10 },
      }
    end

    context "without random seed" do
      subject(:search_space) { described_class.new(param_space) }

      it "returns the correct number of samples" do
        samples = search_space.latin_hypercube_sample(10)
        expect(samples.length).to eq(10)
      end

      it "generates values within specified parameter bounds" do
        samples = search_space.latin_hypercube_sample(20)
        samples.each do |sample|
          expect(sample[:learning_rate]).to be_between(0.01, 0.3)
          expect(sample[:num_leaves]).to be_between(10, 100)
          expect(sample[:max_depth]).to be_between(3, 10)
        end
      end

      it "generates correct types for each parameter" do
        samples = search_space.latin_hypercube_sample(10)
        samples.each do |sample|
          expect(sample[:learning_rate]).to be_a(Float)
          expect(sample[:num_leaves]).to be_a(Integer)
          expect(sample[:max_depth]).to be_a(Integer)
        end
      end

      it "covers the full range with well-spread samples" do
        n = 10
        samples = search_space.latin_hypercube_sample(n)

        num_leaves = samples.pluck(:num_leaves)
        normalized = num_leaves.map { |v| (v.to_f - 10) / (100 - 10) }
        strata = normalized.map { |v| (v * n).floor.clamp(0, n - 1) }

        expect(strata.uniq.size).to be >= n - 5
        expect(strata.min).to be <= 1
        expect(strata).to include(n - 1)
      end
    end

    context "with random seed" do
      it "produces deterministic results with the same seed" do
        search_space1 = described_class.new(param_space, random_seed: 42)
        search_space2 = described_class.new(param_space, random_seed: 42)

        samples1 = search_space1.latin_hypercube_sample(10)
        samples2 = search_space2.latin_hypercube_sample(10)

        expect(samples1).to eq(samples2)
      end

      it "produces different results with different seeds" do
        search_space1 = described_class.new(param_space, random_seed: 42)
        search_space2 = described_class.new(param_space, random_seed: 99)

        samples1 = search_space1.latin_hypercube_sample(10)
        samples2 = search_space2.latin_hypercube_sample(10)

        expect(samples1).not_to eq(samples2)
      end
    end
  end

  describe "log-scale detection" do
    context "when max/min ratio is >= 20 and both values are positive" do
      subject(:search_space) { described_class.new(param_space) }

      let(:param_space) do
        {
          learning_rate: { min: 0.001, max: 0.5 },
        }
      end

      it "maps the middle of the unit range to the geometric mean for learning_rate (ratio 500x)" do
        value = search_space.from_unit_vector([0.5])[:learning_rate]

        expect(value).to be_within(1e-9).of(Math.sqrt(0.001 * 0.5))
      end

      it "maps a value back to its place on the log scale" do
        expect(search_space.to_unit_vector({ learning_rate: Math.sqrt(0.001 * 0.5) })).to all(be_within(1e-9).of(0.5))
      end
    end

    context "when max/min ratio is < 20" do
      subject(:search_space) { described_class.new(param_space) }

      let(:param_space) do
        {
          max_depth: { min: 3.0, max: 10.0 },
        }
      end

      it "maps the middle of the unit range to the midpoint for small ratio (3.3x)" do
        expect(search_space.from_unit_vector([0.5])[:max_depth]).to be_within(1e-9).of(6.5)
      end
    end

    context "when values include negatives" do
      subject(:search_space) { described_class.new(param_space) }

      let(:param_space) do
        {
          regularization: { min: -1.0, max: 1.0 },
        }
      end

      it "maps the middle of the unit range to the midpoint for negative min value" do
        expect(search_space.from_unit_vector([0.5])[:regularization]).to be_within(1e-9).of(0.0)
      end
    end

    context "at the ratio boundary" do
      it "uses a log scale when the ratio is exactly 20" do
        value = described_class.new({ x: { min: 1.0, max: 20.0 } }).from_unit_vector([0.5])[:x]

        expect(value).to be_within(1e-9).of(Math.sqrt(20.0))
      end

      it "uses a linear scale when the ratio is just under 20" do
        value = described_class.new({ x: { min: 1.0, max: 19.9 } }).from_unit_vector([0.5])[:x]

        expect(value).to be_within(1e-9).of(10.45)
      end
    end
  end

  describe "edge cases" do
    context "with integer range of 1" do
      subject(:search_space) { described_class.new(param_space) }

      let(:param_space) { { single_int: { min: 5, max: 5 } } }

      it "handles single-value integer ranges" do
        point = search_space.random_point
        expect(point[:single_int]).to eq(5)
      end

      it "handles unit vector conversion for single value" do
        unit_vector = search_space.to_unit_vector({ single_int: 5 })
        expect(unit_vector).to eq([0.0])

        converted = search_space.from_unit_vector([0.5])
        expect(converted[:single_int]).to eq(5)
      end
    end

    context "with negative ranges" do
      subject(:search_space) { described_class.new(param_space) }

      let(:param_space) { { negative_param: { min: -10, max: -1 } } }

      it "handles negative parameter ranges" do
        point = search_space.random_point
        expect(point[:negative_param]).to be_between(-10, -1)
      end
    end
  end

  describe ".validate!" do
    let(:label) { "optimization.hyperparameter_search_space" }

    it "accepts entries with numeric bounds where min is at most max" do
      space = { "a" => { "min" => 0.5, "max" => 0.9 }, "b" => { "min" => 3, "max" => 3 } }

      expect { described_class.validate!(space, label) }.not_to raise_error
    end

    it "raises when the space is not a hash or is empty" do
      [nil, [], {}].each do |space|
        expect { described_class.validate!(space, label) }
          .to raise_error(Ltr::ConfigurationError, /#{label} must be a non-empty hash/)
      end
    end

    it "raises when an entry is not a hash" do
      expect { described_class.validate!({ "a" => 3 }, label) }
        .to raise_error(Ltr::ConfigurationError, /#{label}\.a must be a hash with min and max/)
    end

    it "raises and names the bound when min or max is missing, misspelled or not a number" do
      { "min" => { "mn" => 1, "max" => 2 }, "min " => { "min" => "1", "max" => 2 }, "max" => { "min" => 1, "max" => nil } }.each do |bound, entry|
        expect { described_class.validate!({ "a" => entry }, label) }
          .to raise_error(Ltr::ConfigurationError, /#{label}\.a\.#{bound.strip} must be a number/)
      end
    end

    it "raises when min is above max" do
      expect { described_class.validate!({ "a" => { "min" => 10, "max" => 3 } }, label) }
        .to raise_error(Ltr::ConfigurationError, /#{label}\.a min must be at most max \(got 10 and 3\)/)
    end
  end
end
