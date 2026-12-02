# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Optimize::CholeskyDecomposition do
  describe ".decompose" do
    it "satisfies L * L^T = K" do
      matrix = Matrix[[4.0, 2.0, 0.5], [2.0, 5.0, 1.0], [0.5, 1.0, 3.0]]

      lower = described_class.decompose(matrix)
      n = lower.length

      reconstructed = Array.new(n) { Array.new(n, 0.0) }
      n.times do |i|
        n.times do |j|
          reconstructed[i][j] = (0...n).sum { |k| lower[i][k] * lower[j][k] }
        end
      end

      original = matrix.to_a
      n.times do |i|
        n.times do |j|
          expect(reconstructed[i][j]).to be_within(1e-10).of(original[i][j]),
            "L*L^T[#{i}][#{j}]=#{reconstructed[i][j]} != K[#{i}][#{j}]=#{original[i][j]}"
        end
      end
    end
  end

  describe ".decompose with a matrix that is not positive definite" do
    it "adds jitter to the diagonal until the factorization succeeds" do
      singular = Matrix[[1.0, 1.0], [1.0, 1.0]]

      lower = described_class.decompose(singular)

      expect(lower[0][0]).to be_within(1e-6).of(1.0)
      expect(lower[1][0]).to be_within(1e-6).of(1.0)
      expect(lower[1][1]).to be > 0.0
      expect(lower[0][1]).to eq(0.0)
    end

    it "raises when even the maximum jitter cannot fix it" do
      indefinite = Matrix[[1.0, 2.0], [2.0, 1.0]]

      expect { described_class.decompose(indefinite) }
        .to raise_error(RuntimeError, /Cholesky decomposition failed: matrix not positive definite/)
    end
  end

  describe ".solve" do
    it "solves a larger system correctly" do
      matrix = Matrix[[4.0, 2.0, 1.0], [2.0, 5.0, 2.0], [1.0, 2.0, 6.0]]
      expected_x = [1.0, 2.0, 3.0]
      b = [11.0, 18.0, 23.0]

      lower = described_class.decompose(matrix)
      x = described_class.solve(lower, b)

      expected_x.each_with_index do |expected, i|
        expect(x[i]).to be_within(1e-8).of(expected)
      end
    end
  end

  describe ".forward_substitute" do
    it "solves L y = b for lower triangular L" do
      lower = [[2.0, 0.0], [1.0, 3.0]]
      b = [4.0, 7.0]

      y = described_class.forward_substitute(lower, b)

      expect(y[0]).to be_within(1e-10).of(2.0)
      expect(y[1]).to be_within(1e-10).of(5.0 / 3.0)
    end
  end

  describe ".back_substitute_transpose" do
    it "solves L^T x = y for lower triangular L" do
      lower = [[2.0, 0.0], [1.0, 3.0]]
      y = [5.0, 3.0]

      x = described_class.back_substitute_transpose(lower, y)

      expect(x[0]).to be_within(1e-10).of(2.0)
      expect(x[1]).to be_within(1e-10).of(1.0)
    end
  end
end
