# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Data::RowStore do
  describe "#append" do
    it "pads earlier rows with nil when a later row introduces a new key" do
      store = described_class.from_rows([{ qid: 1 }, { qid: 2, score: 0.5 }])

      expect(store.pluck(:score)).to eq([nil, 0.5])
    end

    it "pads a row with nil for the keys it omits" do
      store = described_class.from_rows([{ qid: 1, score: 0.5 }, { qid: 2 }])

      expect(store.pluck(:score)).to eq([0.5, nil])
      expect(store.row_at(1)).to eq(qid: 2, score: nil)
      expect(store.to_dataframe.size).to eq(2)
    end

    it "stores string keys as symbols" do
      store = described_class.from_rows([{ "qid" => 1 }])

      expect(store.keys).to eq([:qid])
    end
  end

  describe "#clear" do
    it "drops the rows and the columns" do
      store = described_class.from_rows([{ qid: 1 }])

      store.clear

      expect(store).to be_empty
      expect(store.keys).to eq([])
    end
  end

  describe "#each" do
    it "returns an enumerator over the rows when no block is given" do
      store = described_class.from_rows([{ qid: 1 }, { qid: 2 }])

      expect(store.each.map { |row| row[:qid] }).to eq([1, 2])
    end
  end

  describe "#set_column" do
    it "raises when the values do not match the row count" do
      store = described_class.from_rows([{ qid: 1 }, { qid: 2 }])

      expect { store.set_column(:score, [0.1]) }.to raise_error(ArgumentError, "Column length mismatch")
    end

    it "copies the values so later changes to the input do not reach the store" do
      store = described_class.from_rows([{ qid: 1 }])
      values = [0.1]

      store.set_column(:score, values)
      values[0] = 0.9

      expect(store.pluck(:score)).to eq([0.1])
    end
  end

  describe "#update_column" do
    it "replaces each value with the block result, passing the value and its row index" do
      store = described_class.from_rows([{ qid: 1, score: 10 }, { qid: 2, score: 20 }])

      store.update_column(:score) { |value, index| value + index }

      expect(store.pluck(:score)).to eq([10, 21])
    end
  end

  describe "#merge_row" do
    it "overwrites existing values and adds new columns for that row only" do
      store = described_class.from_rows([{ qid: 1, score: 0.1 }, { qid: 2, score: 0.2 }])

      store.merge_row(1, score: 0.9, rank: 1)

      expect(store.to_a).to eq([{ qid: 1, score: 0.1, rank: nil }, { qid: 2, score: 0.9, rank: 1 }])
    end
  end

  describe "#delete_column" do
    it "removes the column by string or symbol key" do
      store = described_class.from_rows([{ qid: 1, score: 0.1 }])

      store.delete_column("score")

      expect(store.keys).to eq([:qid])
    end
  end

  describe "#reorder_columns" do
    let(:store) { described_class.from_rows([{ qid: 1, score: 0.1, doc: "a" }, { qid: 2, score: 0.2, doc: "b" }]) }

    it "puts the columns in the given order and keeps their values" do
      store.reorder_columns([:doc, :qid, :score])

      expect(store.keys).to eq([:doc, :qid, :score])
      expect(store.pluck(:doc)).to eq(["a", "b"])
    end

    it "raises when a column is missing" do
      expect { store.reorder_columns([:doc, :qid]) }.to raise_error(ArgumentError, /score/)
    end

    it "raises when a key is unknown" do
      expect { store.reorder_columns([:doc, :qid, :score, :extra]) }.to raise_error(ArgumentError, /extra/)
    end

    it "raises when a key is repeated" do
      expect { store.reorder_columns([:doc, :qid, :score, :doc]) }.to raise_error(ArgumentError, /doc/)
    end
  end

  describe "#add_column" do
    it "fills existing rows with the default and leaves a present column alone" do
      store = described_class.from_rows([{ qid: 1 }, { qid: 2 }])

      store.add_column(:flag, default: 0).add_column(:qid, default: 99)

      expect(store.pluck(:flag)).to eq([0, 0])
      expect(store.pluck(:qid)).to eq([1, 2])
    end
  end

  describe "#group_by" do
    it "returns a row store per block result, keeping each group's rows in order" do
      store = described_class.from_rows([{ qid: 1, doc: "a" }, { qid: 2, doc: "b" }, { qid: 1, doc: "c" }])

      groups = store.group_by { |row| row[:qid] }

      expect(groups.keys).to eq([1, 2])
      expect(groups[1].pluck(:doc)).to eq(%w[a c])
      expect(groups[2].pluck(:doc)).to eq(%w[b])
    end
  end

  describe "#select_indices" do
    it "copies the rows at the given indices in the order given" do
      store = described_class.from_rows([{ qid: 1 }, { qid: 2 }, { qid: 3 }])

      selected = store.select_indices([2, 0])

      expect(selected.pluck(:qid)).to eq([3, 1])
      expect(store.length).to eq(3)
    end
  end

  describe "#concat" do
    it "appends the rows of another store, padding columns only one store has" do
      store = described_class.from_rows([{ qid: 1 }])

      store.concat(described_class.from_rows([{ qid: 2, score: 0.5 }]))

      expect(store.to_a).to eq([{ qid: 1, score: nil }, { qid: 2, score: 0.5 }])
    end
  end

  describe "#to_dataframe" do
    it "exports every column with one value per row" do
      store = described_class.from_rows([{ qid: 1, score: 0.1 }, { qid: 2, score: 0.5 }])

      df = store.to_dataframe

      expect(df.keys).to eq(["qid", "score"])
      expect(df[:qid].to_a).to eq([1, 2])
      expect(df[:score].to_a).to eq([0.1, 0.5])
    end
  end
end
