# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Deploy::FeatureStoreDeployer do
  include_context "tmp_file_helper"

  let(:modelling_dataset_path) { "tmp/ltr/dataset.csv" }

  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      modelling_dataset_path: modelling_dataset_path,
      feature_store: {
        "features" => ["view_count", "purchase_conversion"],
      },
      ssm: { "enabled" => false },
      ssm_enabled?: false,
      doc_id_field: "product_id"
    )
  end

  let(:modelling_dataset) do
    Rover::DataFrame.new([
      { qid: 0, product_id: "1", view_count: 0, purchase_conversion: nil, split: "train" },
      { qid: 1, product_id: "2", view_count: nil, purchase_conversion: nil, split: "test" },
    ])
  end

  before do
    Ltr::DatasetAggregation::DatasetSaver.call(config, modelling_dataset)
  end

  describe "#call" do
    it "stores zero views for a train doc and leaves out a test-only doc and a doc missing from the CSV" do
      store = described_class.new(config, dataset: {}).call

      expect(store).to eq(
        "view_count" => { "1" => 0.0 },
        "purchase_conversion" => {}
      )
    end
  end
end
