# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::OptionalDependency do
  def stub_gems(limits)
    stub_const("Ltr::OptionalDependency::GEMS", { "rake" => { require_path: "rake", limits: limits } })
  end

  describe "GEMS" do
    it "is listed line by line in the README" do
      readme = File.read(File.expand_path("../../../README.md", __dir__))

      expect(described_class::GEMS.keys.map { |name| described_class.gemfile_line(name) }).to all(satisfy { |line| readme.include?(line) })
    end
  end

  describe ".require!" do
    it "requires an installed library that meets the limits without raising" do
      stub_gems([">= 1"])

      expect { described_class.require!("rake") }.not_to raise_error
    end

    it "raises a MissingDependencyError with the Gemfile line and the feature when the library is missing" do
      stub_const("Ltr::OptionalDependency::GEMS", { "not-a-real-gem" => { require_path: "not_a_real_gem", limits: ["~> 3.1"] } })

      expect { described_class.require!("not-a-real-gem", feature: "the demo feature") }
        .to raise_error(Ltr::MissingDependencyError, /the demo feature.*`gem "not-a-real-gem", "~> 3\.1"`.*\(.*not-a-real-gem.*\)/m)
    end

    it "raises with the Gemfile line and the original message when the installed version is too old" do
      stub_gems([">= 9999"])

      expect { described_class.require!("rake") }
        .to raise_error(Ltr::MissingDependencyError, /`gem "rake", ">= 9999"`.*rake/m)
    end
  end

  describe ".gemfile_line" do
    it "writes every limit as its own argument" do
      stub_gems(["~> 1.2", "< 2"])

      expect(described_class.gemfile_line("rake")).to eq('gem "rake", "~> 1.2", "< 2"')
    end
  end
end
