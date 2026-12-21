# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Optimize::BaseHyperparameters do
  describe ".prepare" do
    it "turns string keys into symbols and keeps symbol keys" do
      input = { "learning_rate" => 0.05, "objective" => "rank:ndcg" }.merge(max_depth: 8)
      result = described_class.prepare(input)

      expect(result).to eq({ learning_rate: 0.05, max_depth: 8, objective: "rank:ndcg" })
    end

    it "removes keys whose value is nil" do
      result = described_class.prepare({ "early_stopping_rounds" => nil, "n_estimators" => 2 })

      expect(result).to eq({ n_estimators: 2 })
    end

    it "keeps keys whose value is false" do
      result = described_class.prepare({ "verbose_eval" => false, "n_estimators" => 2 })

      expect(result).to eq({ verbose_eval: false, n_estimators: 2 })
    end
  end
end
