# frozen_string_literal: true

# Raised when a feature needs a gem that is missing from the host app's Gemfile or is outside its version limits.

class Ltr::MissingDependencyError < Ltr::Error; end
