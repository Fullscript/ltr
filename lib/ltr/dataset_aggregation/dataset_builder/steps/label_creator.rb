# frozen_string_literal: true

class Ltr::DatasetAggregation::DatasetBuilder
  # Creates the raw label for each row from smoothed conversion rates.
  class LabelCreator
    DEFAULT_DENOMINATOR = :impression_count

    def initialize(context)
      @context = context
    end

    # Returns the rows with a `:raw_label` column, which is the weighted sum of the smoothed rate of each rate target.
    # A numerator or denominator column that is missing is added with 0 and a warning.
    # Raises `ArgumentError` if a numerator is bigger than its denominator, unless the rate sets `allow_invariant_violation`.
    # In that case it logs a warning instead.
    def call(aggregated_data)
      return aggregated_data if aggregated_data.empty?

      rate_targets = context.conversion_rate_targets
      backfill_missing_columns!(aggregated_data, rate_targets)

      rate_columns = rate_targets.to_h { |rate| [rate, pluck_rate_columns(aggregated_data, rate)] }
      check_numerator_within_denominator!(rate_targets, rate_columns, aggregated_data)

      priors = rate_targets.to_h { |rate| [rate, compute_prior(rate_columns[rate], rate)] }
      raw_labels = (0...aggregated_data.length).map do |index|
        rate_targets.sum { |rate| rate["weight"].to_f * smoothed_rate(rate_columns[rate], index, priors[rate]) }
      end

      aggregated_data.set_column(:raw_label, raw_labels)
    end

    private

      attr_reader :context

      def backfill_missing_columns!(aggregated_data, rate_targets)
        rate_targets.each do |rate|
          [numerator_key(rate), denominator_key(rate)].each do |column|
            next if aggregated_data.keys.include?(column)

            context.logger.warn(Ltr::DatasetAggregation::CascadeActions.missing_column_warning(rate["name"], column))
            aggregated_data.add_column(column, default: 0)
          end
        end
      end

      def pluck_rate_columns(aggregated_data, rate)
        [aggregated_data.pluck(numerator_key(rate)), aggregated_data.pluck(denominator_key(rate))]
      end

      def check_numerator_within_denominator!(rate_targets, rate_columns, aggregated_data)
        rate_targets.each do |rate|
          allow_violation = rate["allow_invariant_violation"]
          indices = violating_indices(rate_columns[rate], stop_after_first: !allow_violation)
          next if indices.empty?

          if allow_violation
            warn_violations(rate, indices, aggregated_data)
          else
            raise_violation!(rate, indices.first, rate_columns[rate], aggregated_data)
          end
        end
      end

      def violating_indices(columns, stop_after_first:)
        numerators, denominators = columns

        (0...numerators.length).each_with_object([]) do |index, indices|
          next unless numerators[index].to_f > denominators[index].to_f

          indices << index
          break indices if stop_after_first
        end
      end

      def raise_violation!(rate, index, columns, aggregated_data)
        numerators, denominators = columns
        raise ArgumentError,
          "conversion_rate_targets['#{rate["name"]}']: numerator (#{numerator_key(rate)}=#{numerators[index]}) " \
          "exceeds denominator (#{denominator_key(rate)}=#{denominators[index]}) for " \
          "#{cell_description(aggregated_data, index)}. Set allow_invariant_violation: true on this rate to " \
          "permit this and log a warning instead."
      end

      def warn_violations(rate, indices, aggregated_data)
        examples = indices.first(2).map { |index| cell_description(aggregated_data, index) }.join(", ")
        context.logger.warn(
          "conversion_rate_targets['#{rate["name"]}']: #{indices.length} row(s) violate numerator <= denominator " \
          "(e.g. #{examples}) -- allow_invariant_violation is true, proceeding"
        )
      end

      def cell_description(aggregated_data, index)
        row = aggregated_data.row_at(index)
        "qid=#{row[:qid]} #{context.doc_id_field}=#{row[context.doc_id_field.to_sym]}"
      end

      # Beta prior centred on the overall conversion rate. `nu` is how many pseudo-observations the prior is worth.
      def compute_prior(columns, rate)
        numerators, denominators = columns
        numerator_sum = numerators.sum(&:to_f)
        denominator_sum = denominators.sum(&:to_f)
        mu = denominator_sum.zero? ? 0.0 : numerator_sum / denominator_sum
        nu = rate["nu"].to_f

        { mu: mu, alpha: mu * nu, beta: (1 - mu) * nu }
      end

      def smoothed_rate(columns, index, prior)
        numerators, denominators = columns
        numerator_value = numerators[index].to_f
        denominator_value = denominators[index].to_f
        (numerator_value + prior[:alpha]) / (denominator_value + prior[:alpha] + prior[:beta])
      end

      def numerator_key(rate)
        rate["numerator"].to_s.to_sym
      end

      def denominator_key(rate)
        (rate["denominator"] || DEFAULT_DENOMINATOR).to_s.to_sym
      end
  end
end
