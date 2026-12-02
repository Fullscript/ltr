# frozen_string_literal: true

# Factors a kernel matrix into a lower triangle and solves linear systems with it.

module Ltr::Optimize::CholeskyDecomposition
  JITTER_INITIAL = 1e-8
  JITTER_MAX = 1e-2
  MIN_PIVOT = 1e-10

  class << self
    # Returns the lower triangle of the matrix as nested arrays.
    # It tries the matrix as given first. When a pivot is too small, it retries with a small value added to the diagonal.
    # That value starts at `JITTER_INITIAL` and grows ten times per retry.
    # Raises `RuntimeError` once the value passes `JITTER_MAX`.
    def decompose(kernel_matrix)
      matrix_array = kernel_matrix.to_a.map(&:dup)

      jitter = 0.0
      loop do
        lower = factorize(matrix_array, jitter)
        return lower if lower

        # Adding a small value to the diagonal makes a near-singular matrix factorable.
        jitter = jitter.zero? ? JITTER_INITIAL : jitter * 10.0
        raise "Cholesky decomposition failed: matrix not positive definite even with jitter #{jitter}" if jitter > JITTER_MAX
      end
    end

    # Returns the lower triangle, or nil when a pivot is too small.
    def factorize(matrix_array, jitter)
      size = matrix_array.length
      lower = Array.new(size) { Array.new(size, 0.0) }

      size.times do |row|
        (0..row).each do |column|
          sum = (0...column).sum { |k| lower[row][k] * lower[column][k] }

          if row == column
            pivot = matrix_array[row][row] + jitter - sum
            return nil if pivot < MIN_PIVOT

            lower[row][column] = Math.sqrt(pivot)
          else
            lower[row][column] = (matrix_array[row][column] - sum) / lower[column][column]
          end
        end
      end

      lower
    end
    private :factorize

    # Returns `x` where `lower * lower.transpose * x = right_hand_side`.
    def solve(lower, right_hand_side)
      intermediate = forward_substitute(lower, right_hand_side)
      back_substitute_transpose(lower, intermediate)
    end

    # Solves `lower * x = right_hand_side` for `x`, from the first row down.
    def forward_substitute(lower, right_hand_side)
      size = lower.length
      solution = Array.new(size, 0.0)
      size.times do |row|
        sum = (0...row).sum { |column| lower[row][column] * solution[column] }
        solution[row] = (right_hand_side[row] - sum) / lower[row][row]
      end
      solution
    end

    # Solves `lower.transpose * x = intermediate` for `x`, from the last row up.
    def back_substitute_transpose(lower, intermediate)
      size = lower.length
      solution = Array.new(size, 0.0)
      (size - 1).downto(0) do |row|
        sum = ((row + 1)...size).sum { |column| lower[column][row] * solution[column] }
        solution[row] = (intermediate[row] - sum) / lower[row][row]
      end
      solution
    end
  end
end
