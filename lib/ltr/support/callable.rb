# frozen_string_literal: true

# Adds a class level call method that builds the object and calls it.

module Ltr::Callable
  # Builds an instance with the given arguments, then calls it with the block.
  def call(*, **, &)
    new(*, **).call(&)
  end
end
