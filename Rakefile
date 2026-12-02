# frozen_string_literal: true

# Defines the rake tasks for specs, rubocop and YARD docs.

require "rspec/core/rake_task"
require "rubocop/rake_task"
require "yard"

RSpec::Core::RakeTask.new(:spec)
RuboCop::RakeTask.new(:rubocop)

YARD::Rake::YardocTask.new(:yard)

namespace :spec do
  desc "Run the specs against gemfiles/minimal.gemfile, which leaves out the optional gems"
  task :minimal do
    # `bundle exec` sets BUNDLE_LOCKFILE to the root lock, so the minimal run would overwrite it.
    env = {
      "BUNDLE_GEMFILE" => File.expand_path("gemfiles/minimal.gemfile", __dir__),
      "BUNDLE_LOCKFILE" => nil,
    }
    sh env, "bundle check || bundle install"
    sh env, "bundle exec rspec"
  end
end

namespace :yard do
  desc "Print YARD documentation coverage and list undocumented objects"
  task :stats do
    sh "yard stats --list-undoc"
  end
end

task default: [:spec, :rubocop]
