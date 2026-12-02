# frozen_string_literal: true

require "ltr"

require "active_support/testing/time_helpers"
require "ostruct"
require "tempfile"
require "tmpdir"

Dir.glob(File.expand_path("support/**/*.rb", __dir__)).each { |file| require file }

Time.zone = "UTC"

RSpec.configure do |config|
  config.include ActiveSupport::Testing::TimeHelpers

  config.expect_with :rspec do |expectations|
    expectations.include_chain_clauses_in_custom_matcher_descriptions = true
  end

  config.mock_with :rspec do |mocks|
    mocks.verify_partial_doubles = true
  end

  config.shared_context_metadata_behavior = :apply_to_host_groups
  config.disable_monkey_patching!
  config.order = :random
  Kernel.srand config.seed

  config.before do
    Ltr.reset_config!
    Ltr.config.logger = Logger.new(File::NULL)
  end
end
