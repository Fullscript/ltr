# frozen_string_literal: true

# `XGBoost::EvaluationMonitor` builds the eval line and decides which rounds to show, then prints it with a bare `puts`.
# This subclass swaps that `puts` for the logger, so the line format and the period rule stay the gem's own.
class Ltr::Train::EvalLogger < XGBoost::EvaluationMonitor
  # `period` is the configured `verbose_eval`. `true` means every round.
  def initialize(period)
    super(period: (period == true) ? 1 : period)
  end

  private

    def puts(message)
      Ltr.config.logger.info(message.chomp)
    end
end
