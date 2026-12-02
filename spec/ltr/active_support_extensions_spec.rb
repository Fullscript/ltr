# frozen_string_literal: true

require "open3"
require "rbconfig"

RSpec.describe "ActiveSupport core extensions" do
  def evaluate_in_fresh_process(code)
    lib_path = File.expand_path("../../lib", __dir__)
    output, status = Open3.capture2e(RbConfig.ruby, "-I", lib_path, "-e", %(require "ltr"; #{code}))
    expect(status).to be_success, output
    output.lines.last.to_s.strip
  end

  it "does not define String#squish, which the gem does not use" do
    expect(evaluate_in_fresh_process('print "a".respond_to?(:squish)')).to eq("false")
  end

  it "does not define Integer#kilobytes, which the gem does not use" do
    expect(evaluate_in_fresh_process("print 1.respond_to?(:kilobytes)")).to eq("false")
  end

  it "defines the extensions the gem uses" do
    code = 'print [Object.new.respond_to?(:blank?), "".respond_to?(:presence), [].respond_to?(:pluck), {}.respond_to?(:index_with), "".respond_to?(:safe_constantize), 1.days.respond_to?(:ago), Date.respond_to?(:current), Date.today.respond_to?(:beginning_of_day)].all?'
    expect(evaluate_in_fresh_process(code)).to eq("true")
  end

  it "encodes a Time as ISO8601 and NaN as null in to_json" do
    code = "print({ t: Time.utc(2026, 1, 2, 3, 4, 5), n: Float::NAN }.to_json)"
    expect(evaluate_in_fresh_process(code)).to eq('{"t":"2026-01-02T03:04:05.000Z","n":null}')
  end
end
