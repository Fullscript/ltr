# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::ColumnName do
  describe ".validate!" do
    it "returns a safe identifier as a string, accepting a symbol" do
      expect(described_class.validate!(:add_to_cart, "cascade action")).to eq("add_to_cart")
    end

    it "rejects names that are not lowercase snake case identifiers" do
      ["Market", "1market", "market name", "market;drop", "mar-ket", "", "market\n"].each do |name|
        expect { described_class.validate!(name, "additional_qid_field") }
          .to raise_error(Ltr::ConfigurationError, /additional_qid_field '#{Regexp.escape(name)}' is not a usable column name/)
      end
    end

    it "rejects a name that collides with a fixed staging column and lists the reserved names" do
      %w[query_id doc_id scores_json generated_json rowid rn positives].each do |name|
        expect { described_class.validate!(name, "cascade action") }
          .to raise_error(Ltr::ConfigurationError, /cascade action '#{name}' collides with a reserved column \(.*scores_json.*\)/)
      end
    end
  end

  describe ".quote_column" do
    it "wraps the name in double quotes so a SQL keyword is a safe column name" do
      expect(described_class.quote_column("order")).to eq('"order"')
    end

    it "doubles an embedded double quote so the name cannot end the identifier" do
      expect(described_class.quote_column('a"b')).to eq('"a""b"')
    end
  end

  describe ".quote_literal" do
    it "wraps the value in single quotes" do
      expect(described_class.quote_literal("/tmp/staging")).to eq("'/tmp/staging'")
    end

    it "doubles embedded single quotes so the value cannot end the literal" do
      expect(described_class.quote_literal("/tmp/o'brien'; DROP TABLE x")).to eq("'/tmp/o''brien''; DROP TABLE x'")
    end
  end
end
