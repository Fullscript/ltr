# frozen_string_literal: true

require "tmpdir"

module UbiConfigHelper
  EXAMPLE_CONFIG_PATH = File.expand_path("../../lib/ltr/configuration/example_config.yml", __dir__)

  # Builds a real `Ltr::ConfigLoader` from the example config with `dataset_builder` overrides.
  def build_ubi_config(dataset_builder = {})
    Dir.mktmpdir("ubi-config") do |dir|
      override_path = File.join(dir, "override.yml")
      File.write(override_path, { "dataset_builder" => dataset_builder }.to_yaml)
      Ltr::ConfigLoader.new(base_config_path: EXAMPLE_CONFIG_PATH, override_config_path: override_path)
    end
  end
end

RSpec.configure { |config| config.include UbiConfigHelper }
