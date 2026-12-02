# frozen_string_literal: true

# Requires a gem that only some features need.

module Ltr::OptionalDependency
  GEMS = {
    "aws-sdk-s3" => { require_path: "aws-sdk-s3", limits: ["~> 1"] },
    "aws-sdk-sagemaker" => { require_path: "aws-sdk-sagemaker", limits: ["~> 1"] },
    "aws-sdk-sagemakerruntime" => { require_path: "aws-sdk-sagemakerruntime", limits: ["~> 1"] },
    "aws-sdk-ssm" => { require_path: "aws-sdk-ssm", limits: ["~> 1"] },
    "opensearch-ruby" => { require_path: "opensearch", limits: [">= 4.0.0.pre.beta.5", "< 5.a"] },
    "sqlite3" => { require_path: "sqlite3", limits: ["~> 2.0"] },
  }.freeze

  # Activates the gem within its version limits, then requires it.
  # Raises `Ltr::MissingDependencyError` if the gem is not installed or is outside its version limits.
  # The message holds the Gemfile line to add and the original `LoadError` message.
  def self.require!(gem_name, feature: nil)
    entry = GEMS.fetch(gem_name)
    gem(gem_name, *entry.fetch(:limits))
    require entry.fetch(:require_path)
  rescue LoadError => error
    purpose = feature ? " for #{feature}" : ""
    raise Ltr::MissingDependencyError, "The `#{gem_name}` gem is required#{purpose}. Add `#{gemfile_line(gem_name)}` to your Gemfile. (#{error.message})"
  end

  # Returns the Gemfile line that adds the gem within its version limits.
  def self.gemfile_line(gem_name)
    ["gem #{gem_name.inspect}", *GEMS.fetch(gem_name).fetch(:limits).map(&:inspect)].join(", ")
  end
end
