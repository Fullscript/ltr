# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::PipelineResult do
  subject(:result) { described_class.new(rows: 3, dataset_path: "tmp/d.csv") }

  it "has no status, because a failed pipeline raises" do
    expect(result).not_to respond_to(:status, :success?)
  end

  it "returns a mutable copy of the attributes in #to_h" do
    outputs = result.to_h
    expect(outputs).to eq(rows: 3, dataset_path: "tmp/d.csv")

    outputs[:rows] = 4

    expect(result.to_h[:rows]).to eq(3)
  end

  it "freezes the attributes so a pipeline result cannot be changed after it returns" do
    expect { result.attributes[:rows] = 4 }.to raise_error(FrozenError)
  end
end
