# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Zeitwerk autoloading" do
  it "resolves every path in the tree to the constant its file defines" do
    expect { Zeitwerk::Loader.eager_load_all }.not_to raise_error
  end

  it "exposes the version as Ltr::VERSION" do
    expect(Ltr::VERSION).to match(/\A\d+\.\d+\.\d+\z/)
  end
end
