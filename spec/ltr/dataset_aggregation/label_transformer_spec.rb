# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::LabelTransformer do
  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      dataset_builder: {},
      hyperparameters: {}
    )
  end

  describe ".resolve" do
    [nil, ""].each do |blank_name|
      it "returns the identity transformer for #{blank_name.inspect}" do
        expect(described_class.resolve(blank_name)).to eq(Ltr::DatasetAggregation::IdentityLabelTransformer)
      end
    end

    it "raises a configuration error for a name that does not exist" do
      expect { described_class.resolve("Ltr::NoSuchLabelTransformer") }
        .to raise_error(Ltr::ConfigurationError, /Invalid label_transformer.class 'Ltr::NoSuchLabelTransformer'/)
    end

    {
      "NoMethodError" => "nil.undefined_helper_for_host_load",
      "NameError" => "UndefinedConstantForHostLoad",
    }.each do |error_name, body|
      it "lets an unrelated #{error_name} raised while the host class loads through" do
        Dir.mktmpdir do |dir|
          path = File.join(dir, "host_broken_transformer.rb")
          File.write(path, "#{body}\n")
          Object.autoload(:HostBrokenTransformer, path)

          expect { described_class.resolve("HostBrokenTransformer") }
            .to raise_error(error_name.constantize) { |error| expect(error).not_to be_a(Ltr::ConfigurationError) }
        ensure
          Object.send(:remove_const, :HostBrokenTransformer) if Object.autoload?(:HostBrokenTransformer) || Object.const_defined?(:HostBrokenTransformer, false)
        end
      end
    end
  end

  describe ".call" do
    context "with invalid inputs" do
      it "rejects an array of rows" do
        expect do
          described_class.call([{ raw_label: 1.0 }], config: config)
        end.to raise_error(ArgumentError, "Aggregated data must be a RowStore")
      end

      it "raises when aggregated_data is empty" do
        expect do
          Ltr::DatasetAggregation::LabelTransformer.call(Ltr::Data::RowStore.new, config: config)
        end.to raise_error(ArgumentError, /Aggregated data cannot be empty/)
      end

      it "raises when the RowStore has no :raw_label column" do
        expect do
          Ltr::DatasetAggregation::LabelTransformer.call(Ltr::Data::RowStore.from_rows([{ other: 1 }]), config: config)
        end.to raise_error(ArgumentError, /RowStore must have a :raw_label column/)
      end
    end

    context "when transform is not implemented" do
      it "raises NotImplementedError" do
        expect do
          Ltr::DatasetAggregation::LabelTransformer.call(Ltr::Data::RowStore.from_rows([{ raw_label: 1.0 }]), config: config)
        end.to raise_error(NotImplementedError, /Subclasses must implement the transform method/)
      end
    end
  end
end
