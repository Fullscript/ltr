# frozen_string_literal: true

require "open3"
require_relative "lib/ltr/support/version"

# Ship only what git tracks. A glob also picks up untracked files such as
# editor backups and Python bytecode caches.
package_paths = %w[lib docs scripts LICENSE README.md CHANGELOG.md ARCHITECTURE.md]
# A git hook sets variables that point git at the caller's repo and index. Unset
# them so the list comes from this directory.
git_location_env = %w[
  GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY
  GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR GIT_PREFIX
].to_h { |name| [name, nil] }
git_output, git_status = Open3.capture2(git_location_env, "git", "ls-files", "-z", "--", *package_paths, chdir: __dir__)
raise "git ls-files failed in #{__dir__}. Build the gem from a git checkout." unless git_status.success?

package_files = git_output.split("\0")
raise "git ls-files found no tracked files under #{package_paths.join(" ")} in #{__dir__}." if package_files.empty?

Gem::Specification.new do |spec|
  spec.name = "ltr"
  spec.version = Ltr::VERSION
  spec.authors = ["Fullscript"]
  spec.summary = "Learning-to-rank pipelines for search result reranking"
  spec.description = "Dataset aggregation, Bayesian optimization, XGBoost training, SageMaker " \
    "deployment, and inference services for learning-to-rank search models."
  spec.homepage = "https://github.com/fullscript/ltr"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.3"

  spec.metadata["allowed_push_host"] = "https://rubygems.org"
  spec.metadata["rubygems_mfa_required"] = "true"
  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["changelog_uri"] = "#{spec.homepage}/blob/main/CHANGELOG.md"
  spec.metadata["bug_tracker_uri"] = "#{spec.homepage}/issues"
  spec.metadata["documentation_uri"] = "https://rubydoc.info/gems/ltr"

  spec.files = package_files
  spec.require_paths = ["lib"]

  spec.add_dependency "activesupport", ">= 7.0", "< 9"
  # IO-capable CSV.read
  spec.add_dependency "csv", "~> 3.3"
  spec.add_dependency "json", "< 3"
  spec.add_dependency "matrix", "~> 0.4"
  spec.add_dependency "numo-narray", ">= 0.9", "< 1"
  spec.add_dependency "rover-df", "~> 0.5"
  spec.add_dependency "xgb", ">= 0.11", "< 0.12.2"
  spec.add_dependency "zeitwerk", "~> 2.6"
end
