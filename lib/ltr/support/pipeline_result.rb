# frozen_string_literal: true

# Holds the outputs of a finished pipeline run.

class Ltr::PipelineResult
  # The frozen hash of outputs.
  attr_reader :attributes

  def initialize(**attributes)
    @attributes = attributes.freeze
  end

  # Returns one output of the run by key.
  def [](key)
    attributes[key]
  end

  # Returns a mutable copy of the output hash.
  def to_h
    attributes.dup
  end
end
