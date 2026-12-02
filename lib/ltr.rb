# frozen_string_literal: true

# Loads the gem dependencies and sets up autoloading.
# Exposes the shared gem configuration.

require "csv"
require "digest"
require "erb"
require "fileutils"
require "json"
require "logger"
require "matrix"
require "pathname"
require "stringio"
require "tmpdir"
require "uri"
require "yaml"
require "zlib"

require "active_support"
require "active_support/core_ext/enumerable"
require "active_support/core_ext/object/blank"
require "active_support/core_ext/object/json"
require "active_support/core_ext/string/inflections"
require "active_support/time"
require "numo/narray"
require "rover"
require "xgb"

require "zeitwerk"

loader = Zeitwerk::Loader.for_gem
loader.inflector.inflect("version" => "VERSION")
loader.ignore("#{__dir__}/ltr/deploy/artifacts")
# Collapsed folders define classes directly under Ltr, not under Ltr::<Folder>.
loader.collapse("#{__dir__}/ltr/configuration")
loader.collapse("#{__dir__}/ltr/errors")
loader.collapse("#{__dir__}/ltr/support")
loader.collapse("#{__dir__}/ltr/dataset_aggregation/labels")
loader.collapse("#{__dir__}/ltr/dataset_aggregation/dataset_builder/steps")
loader.collapse("#{__dir__}/ltr/features/encoders")
loader.setup

module Ltr
  class << self
    # Returns the shared gem configuration and builds it on first use.
    def config
      @config ||= Configuration.new
    end

    # Yields the shared configuration to the block.
    def configure
      yield(config)
    end

    # Replaces the shared configuration with a new default one.
    def reset_config!
      @config = Configuration.new
    end
  end
end
