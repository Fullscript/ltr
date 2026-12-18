# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::DatasetAggregation::DatasetBuilder::QueryAggregator do
  let(:base_time) { Time.utc(2025, 1, 1, 0, 0) }

  def build_context(cascade_actions: %w[view add_to_cart purchase], additional_qid_fields: [], cascade_cutoff: true,
    hit_ids_field: "query_response_hit_ids", conversion_rate_targets: [], doc_id_field: "product_id",
    feature_engineering: [], negative_downsample_ratio: nil)
    Ltr::DatasetAggregation::DatasetBuilder::Context.new(
      instance_double(Ltr::ConfigLoader, feature_engineering: feature_engineering),
      query_id_field: "query_id",
      doc_id_field: doc_id_field,
      hit_ids_field: hit_ids_field,
      split_ratios: Ltr::DatasetAggregation::DatasetBuilder::Context::DEFAULT_SPLIT_RATIOS,
      should_shuffle_data: false,
      random_seed: 123,
      additional_qid_fields: additional_qid_fields,
      cascade_actions: cascade_actions,
      conversion_rate_targets: conversion_rate_targets,
      min_documents_per_query: 2,
      cascade_cutoff: cascade_cutoff,
      negative_downsample_ratio: negative_downsample_ratio
    )
  end

  def query_record(scores_by_doc:, events: [], hit_ids: scores_by_doc.keys)
    {
      "query_id" => "q1",
      "user_query" => "query1",
      "timestamp" => base_time,
      "query_attributes" => { "scores" => scores_by_doc },
      "query_response_hit_ids" => hit_ids,
      "events" => events,
    }
  end

  def event(action_name, doc_id)
    { "action_name" => action_name, "product_id" => doc_id }
  end

  describe "#call" do
    it "counts distinct documents and distinct action types independently" do
      context = build_context
      record = query_record(
        scores_by_doc: { "prodA" => { "bm25_name" => 0.9 }, "prodB" => { "bm25_name" => 0.5 } },
        events: [event("view", "prodA"), event("purchase", "prodA"), event("view", "prodB")]
      )

      results = described_class.new(context).call([record]).to_a

      prod_a = results.find { |row| row[:product_id] == "prodA" }
      prod_b = results.find { |row| row[:product_id] == "prodB" }
      expect(prod_a[:view_count]).to eq(1)
      expect(prod_a[:purchase_count]).to eq(1)
      expect(prod_b[:view_count]).to eq(1)
    end

    it "turns a boolean score into 1 or 0, leaves out a nil, hash or array score and counts a true bm25 score" do
      context = build_context
      record = query_record(
        scores_by_doc: {
          "prodA" => { "bm25_name" => false, "bm25_brand" => 0.5, "bm25_title" => nil, "bm25_flag" => true,
                       "is_mobile" => true, "is_pc" => false, "relevancy" => { "x" => 1 }, "popularity" => [1], "query_type" => "brand" },
        },
        events: [event("view", "prodA")]
      )

      row = described_class.new(context).call([record]).to_a.first

      expect(row).to include(bm25_name: 0, bm25_flag: 1, bm25_brand: 0.5, is_mobile: 1, is_pc: 0, query_type: "brand", bm25_fields_matched: 2)
      expect(row.keys).not_to include(:bm25_title, :relevancy, :popularity)
    end

    it "gives two queries one qid when their additional qid values are 1 and \"1\"" do
      context = build_context(additional_qid_fields: ["shard"])
      first = query_record(scores_by_doc: { "prodA" => { "bm25_name" => 1.0 } }, events: [event("view", "prodA")]).merge("shard" => 1)
      second = first.merge("query_id" => "q2", "shard" => "1")

      rows = described_class.new(context).call([first, second]).to_a

      expect(rows.pluck(:qid).uniq).to eq([1])
    end

    it "takes no qid number for a query that adds no rows" do
      context = build_context
      scores = { "prodA" => { "bm25_name" => 1.0 }, "prodB" => { "bm25_name" => 0.5 } }
      empty = query_record(scores_by_doc: scores, events: [event("view", "prodUnranked")])
      first = query_record(scores_by_doc: scores, events: [event("view", "prodA")]).merge("user_query" => "first")
      second = first.merge("user_query" => "second")
      same_as_empty = empty.merge("events" => [event("view", "prodA")])

      rows = described_class.new(context).call([empty, first, second, same_as_empty]).to_a

      expect(rows.map { |row| [row[:user_query], row[:qid]] }.uniq).to eq([["first", 1], ["second", 2], ["query1", 3]])
    end

    it "gives every cascade action a count column of zeros when no event has that action" do
      context = build_context
      record = query_record(
        scores_by_doc: { "prodA" => { "bm25_name" => 0.9 }, "prodB" => { "bm25_name" => 0.5 } },
        events: [event("view", "prodA")]
      )

      results = described_class.new(context).call([record]).to_a

      expect(results.pluck(:purchase_count, :add_to_cart_count)).to all(eq([0, 0]))
    end

    it "gives a document with no event for an action 0 when another document has that action" do
      context = build_context
      record = query_record(
        scores_by_doc: { "prodA" => { "bm25_name" => 0.9 }, "prodB" => { "bm25_name" => 0.5 } },
        events: [event("purchase", "prodA"), event("view", "prodB")]
      )

      results = described_class.new(context).call([record]).to_a

      expect(results.find { |row| row[:product_id] == "prodB" }).to include(purchase_count: 0, add_to_cart_count: 0)
    end

    it "matches an event with an Integer doc id to the String doc id in the scores" do
      context = build_context
      record = query_record(
        scores_by_doc: { "12" => { "bm25_name" => 0.9 }, "13" => { "bm25_name" => 0.5 } },
        events: [event("view", 12)]
      )

      results = described_class.new(context).call([record]).to_a

      expect(results.find { |row| row[:product_id] == "12" }).to include(view_count: 1, impression_count: 1)
    end

    it "credits one impression to every doc at or above the deepest cascade action, and drops rows below it" do
      context = build_context
      record = query_record(
        scores_by_doc: {
          "prod1" => { "bm25_name" => 0.9 },
          "prod2" => { "bm25_name" => 0.8 },
          "prod3" => { "bm25_name" => 0.7 },
          "prod4" => { "bm25_name" => 0.6 },
          "prod5" => { "bm25_name" => 0.5 },
        },
        events: [event("view", "prod4")]
      )

      results = described_class.new(context).call([record]).to_a
      product_ids = results.pluck(:product_id)

      expect(product_ids).to contain_exactly("prod1", "prod2", "prod3", "prod4")
      results.each { |row| expect(row[:impression_count]).to eq(1) }
    end

    it "produces summed session frequencies after aggregation" do
      context = build_context
      records = [
        query_record(scores_by_doc: { "prodA" => { "bm25_name" => 0.9 } }, events: [event("view", "prodA")]),
        query_record(scores_by_doc: { "prodA" => { "bm25_name" => 0.9 } }, events: [event("view", "prodA")]),
        query_record(scores_by_doc: { "prodA" => { "bm25_name" => 0.9 } }, events: []),
      ]
      records[2] = query_record(
        scores_by_doc: { "prodA" => { "bm25_name" => 0.9 } },
        events: [event("purchase", "prodA")]
      )

      query_aggregated = described_class.new(context).call(records)
      aggregated = Ltr::DatasetAggregation::DatasetBuilder::UserQueryAggregator.new(context).call(query_aggregated)
      row = aggregated.to_a.find { |r| r[:product_id] == "prodA" }

      expect(row[:impression_count]).to eq(3)
      expect(row[:view_count]).to eq(2)
    end

    it "only lets configured actions define the cutoff and credit impressions" do
      context = build_context(cascade_actions: %w[view add_to_cart purchase])
      record = query_record(
        scores_by_doc: {
          "prodA" => { "bm25_name" => 0.9 },
          "prodB" => { "bm25_name" => 0.8 },
          "prodC" => { "bm25_name" => 0.7 },
        },
        events: [event("view", "prodA"), event("add_to_favorites", "prodC")]
      )

      results = described_class.new(context).call([record]).to_a
      product_ids = results.pluck(:product_id)

      expect(product_ids).to contain_exactly("prodA")
    end

    it "still emits a non-cascade action's count column on docs that are examined" do
      context = build_context(cascade_actions: %w[view add_to_cart purchase])
      record = query_record(
        scores_by_doc: { "prodA" => { "bm25_name" => 0.9 }, "prodB" => { "bm25_name" => 0.8 } },
        events: [event("add_to_favorites", "prodA"), event("view", "prodB")]
      )

      results = described_class.new(context).call([record]).to_a
      prod_a = results.find { |row| row[:product_id] == "prodA" }

      expect(prod_a[:add_to_favorites_count]).to eq(1)
    end

    it "contributes no rows when a record has events but no configured cascade action" do
      context = build_context
      record = query_record(
        scores_by_doc: { "prodA" => { "bm25_name" => 0.9 }, "prodB" => { "bm25_name" => 0.8 } },
        events: [event("add_to_favorites", "prodA")]
      )

      results = described_class.new(context).call([record]).to_a

      expect(results).to be_empty
    end

    it "logs before/after row counts for the examination step" do
      context = build_context
      record = query_record(
        scores_by_doc: { "prodA" => { "bm25_name" => 0.9 }, "prodB" => { "bm25_name" => 0.8 } },
        events: [event("view", "prodA")]
      )

      expect(context.logger).to receive(:info).with(/Cascade examination: 2 -> 1 rows \(1 dropped as unexamined\)/)

      described_class.new(context).call([record])
    end

    it "does not let a doc with invalid scores set the cutoff, even if it has a configured action" do
      context = build_context
      record = query_record(
        scores_by_doc: {
          "prodA" => { "bm25_name" => 0.9 },
          "prodB" => {},
          "prodC" => { "bm25_name" => 0.7 },
        },
        events: [event("purchase", "prodB")]
      )

      results = described_class.new(context).call([record]).to_a

      expect(results.pluck(:product_id)).to be_empty
    end

    it "takes positions and the cutoff from query_response_hit_ids, not the scores hash order" do
      context = build_context
      record = query_record(
        scores_by_doc: {
          "prod1" => { "bm25_name" => 0.9 },
          "prod2" => { "bm25_name" => 0.8 },
          "prod3" => { "bm25_name" => 0.7 },
        },
        hit_ids: %w[prod3 prod1 prod2],
        events: [event("view", "prod1")]
      )

      results = described_class.new(context).call([record]).to_a

      expect(results.to_h { |row| [row[:product_id], row[:original_position]] }).to eq("prod3" => 1, "prod1" => 2)
    end

    it "drops a scored doc that query_response_hit_ids does not list" do
      context = build_context
      record = query_record(
        scores_by_doc: { "prod1" => { "bm25_name" => 0.9 }, "prod2" => { "bm25_name" => 0.8 } },
        hit_ids: %w[prod1],
        events: [event("view", "prod1"), event("view", "prod2")]
      )

      results = described_class.new(context).call([record]).to_a

      expect(results.pluck(:product_id)).to eq(["prod1"])
    end

    it "takes positions from the configured hit_ids_field" do
      record = query_record(
        scores_by_doc: { "prod1" => { "bm25_name" => 0.9 }, "prod2" => { "bm25_name" => 0.8 } },
        hit_ids: nil,
        events: [event("view", "prod1")]
      ).merge("shown_ids" => %w[prod2 prod1])

      results = described_class.new(build_context(hit_ids_field: "shown_ids")).call([record]).to_a

      expect(results.to_h { |row| [row[:product_id], row[:original_position]] }).to eq("prod2" => 1, "prod1" => 2)
    end

    context "when cascade_cutoff is off" do
      let(:record) do
        query_record(
          scores_by_doc: { "prod1" => { "bm25_name" => 0.9 }, "prod2" => { "bm25_name" => 0.8 }, "prod3" => { "bm25_name" => 0.7 } },
          events: [event("view", "prod2")]
        )
      end

      it "keeps the documents below the cutoff with zero impressions" do
        results = described_class.new(build_context(cascade_cutoff: false)).call([record]).to_a

        expect(results.to_h { |row| [row[:product_id], row[:impression_count]] }).to eq("prod1" => 1, "prod2" => 1, "prod3" => 0)
        expect(results.last).to include(original_position: 3, bm25_name: 0.7)
      end

      it "still emits no rows for a session with no cascade action" do
        record = query_record(scores_by_doc: { "prodA" => { "bm25_name" => 0.9 } }, events: [event("add_to_favorites", "prodA")])

        expect(described_class.new(build_context(cascade_cutoff: false)).call([record]).to_a).to be_empty
      end

      it "logs the unexamined rows as kept rather than dropped" do
        context = build_context(cascade_cutoff: false)

        expect(context.logger).to receive(:info).with("Cascade examination: 3 rows, 2 examined, 1 kept with zero impressions")

        described_class.new(context).call([record])
      end
    end

    it "uses whatever cascade_actions the context provides, not a hardcoded set" do
      context = build_context(cascade_actions: %w[click add_to_bag])
      record = query_record(
        scores_by_doc: { "prodA" => { "bm25_name" => 0.9 }, "prodB" => { "bm25_name" => 0.8 } },
        events: [event("click", "prodA")]
      )

      results = described_class.new(context).call([record]).to_a

      expect(results.pluck(:product_id)).to contain_exactly("prodA")
      expect(results.first[:click_count]).to eq(1)
    end

    describe "request feature engineering" do
      let(:methods) { %w[rank relative_score] }
      let(:shoes) do
        query_record(
          scores_by_doc: {
            "P1" => { "bm25_name" => 4 },
            "P2" => { "bm25_name" => 2 },
            "neg-a" => { "bm25_name" => 1 },
            "neg-b" => { "bm25_name" => 10 },
            "not-shown" => { "bm25_name" => 50 },
            "empty" => {},
          },
          hit_ids: %w[P1 P2 neg-a neg-b P1 empty],
          events: [event("view", "P2")]
        ).merge("user_query" => "shoes")
      end

      it "calculates from the canonical hits before cutting off unexamined rows" do
        context = build_context(feature_engineering: methods)
        rows = described_class.new(context).call([shoes]).to_a

        expect(rows.pluck(:product_id, :original_position, :bm25_name_rank, :bm25_name_relative_score))
          .to eq([["P1", 1, 2, 0.4], ["P2", 2, 3, 0.2]])
        expect(context.feature_names).to include(:bm25_name_rank, :bm25_name_relative_score)
      end

      it "keeps full-request values when the highest-scoring hit is downsampled" do
        context = build_context(feature_engineering: methods, cascade_cutoff: false, negative_downsample_ratio: 0.5)
        rows = described_class.new(context).call([shoes])
        combined = Ltr::DatasetAggregation::DatasetBuilder::UserQueryAggregator.new(context).call(rows)
        sampled = Ltr::DatasetAggregation::DatasetBuilder::NegativeDownsampler.new(context).call(combined)

        expect(combined.to_a.pluck(:product_id, :bm25_name_rank, :bm25_name_relative_score))
          .to eq([["P1", 2, 0.4], ["P2", 3, 0.2], ["neg-a", 4, 0.1], ["neg-b", 1, 1.0]])
        expect(sampled.to_a.pluck(:product_id, :bm25_name_rank, :bm25_name_relative_score))
          .to eq([["P1", 2, 0.4], ["P2", 3, 0.2], ["neg-a", 4, 0.1]])
      end

      methods_and_values = [[nil, 42, 0.7], [[], 42, 0.7], [%w[rank], 1, 0.7], [%w[relative_score], 42, 1.0]]
      methods_and_values.each do |configured_methods, rank, relative_score|
        it "only replaces incoming columns for methods #{configured_methods.inspect}" do
          context = build_context(feature_engineering: configured_methods)
          record = query_record(
            scores_by_doc: { "A" => { "bm25_name" => 2, "bm25_name_rank" => 42, "bm25_name_relative_score" => 0.7 } },
            events: [event("view", "A")]
          )

          row = described_class.new(context).call([record]).first

          expect(row).to include(bm25_name_rank: rank, bm25_name_relative_score: relative_score)
        end
      end

      it "derives only eligible numeric scores and never falls back to an incoming derived name" do
        context = build_context(feature_engineering: methods)
        scores = {
          "A" => { "relevancy" => 4, "bm25_bool" => true, "bm25_text" => "9", "bm25_category" => "brand",
                   "bm25_ghost_rank" => 123, "bm25_fields_matched" => 99, "bm25_fields_matched_rank" => 17,
                   "bm25_bool_rank_rank" => 8, "cosine_similarity" => 10 },
          "B" => { "relevancy" => Float::NAN, "relevancy_rank" => 92, "bm25_bool" => false, "bm25_text_rank" => 55 },
        }.transform_values(&:freeze).freeze
        allow(context.logger).to receive(:warn)

        rows = described_class.new(context).call([query_record(scores_by_doc: scores, events: [event("view", "B")])])

        expect(rows.first).to include(
          relevancy_rank: 1, relevancy_relative_score: 1.0, bm25_bool_rank: 1, bm25_bool_relative_score: 1.0,
          bm25_fields_matched: 4, bm25_text: "9", bm25_category: "brand", bm25_bool_rank_rank: 8, bm25_fields_matched_rank: 17
        )
        expect(rows.row_at(1)).to include(relevancy_rank: nil, relevancy_relative_score: nil, bm25_bool_rank: -1, bm25_bool_relative_score: 0.0)
        expect(rows.keys).not_to include(:bm25_ghost_rank, :bm25_ghost_rank_rank, :bm25_text_rank, :bm25_category_rank,
          :bm25_fields_matched_relative_score, :cosine_similarity_rank)
        expect(context.logger).to have_received(:warn).with(a_string_including("bm25_fields_matched")).once
      end

      it "does not let a generated score shadow the document ID" do
        context = build_context(feature_engineering: methods, doc_id_field: "bm25_name_rank")
        record = query_record(
          scores_by_doc: { "A" => { "bm25_name" => 2 } },
          events: [{ "action_name" => "view", "bm25_name_rank" => "A" }]
        )

        expect(described_class.new(context).call([record]).first).to include(bm25_name_rank: "A", bm25_name_relative_score: 1.0)
        expect(context.feature_names).not_to include(:bm25_name_rank)
      end

      it "carries each winning row's request scores through grouping without borrowing a missing feature" do
        context = build_context(feature_engineering: methods, cascade_cutoff: false, additional_qid_fields: ["query_type"])
        older = query_record(
          scores_by_doc: { "A" => { "bm25_name" => 10, "bm25_brand" => 5 }, "B" => { "bm25_name" => 6 }, "C" => { "bm25_name" => 2 } },
          events: [event("view", "B")]
        ).merge("query_type" => "brand")
        newer = query_record(
          scores_by_doc: { "A" => { "bm25_name" => 5, "bm25_brand_rank" => 99 }, "D" => { "bm25_name" => 4 } },
          events: [event("view", "D")]
        ).merge("query_id" => "q2", "timestamp" => base_time + 1, "query_type" => "brand")

        rows = described_class.new(context).call([older, newer])
        combined = Ltr::DatasetAggregation::DatasetBuilder::UserQueryAggregator.new(context).call(rows)

        expect(combined.to_a.pluck(:qid, :product_id, :bm25_name, :bm25_name_rank, :bm25_name_relative_score, :impression_count))
          .to eq([[1, "A", 5, 1, 1.0, 2], [1, "B", 6, 2, 0.6, 1], [1, "C", 2, 3, 0.2, 0], [1, "D", 4, 2, 0.8, 1]])
        expect(combined.keys).not_to include(:bm25_brand, :bm25_brand_rank, :bm25_brand_relative_score)
      end

      it "keeps the examined or earlier source row on selector ties, including its derived scores" do
        context = build_context(feature_engineering: methods, cascade_cutoff: false)
        first = query_record(
          scores_by_doc: { "A" => { "bm25_name" => 2 }, "B" => { "bm25_name" => 10 } },
          events: [event("view", "A")]
        )
        second = query_record(
          scores_by_doc: { "C" => { "bm25_name" => 1 }, "A" => { "bm25_name" => 5 } },
          events: [event("view", "A")]
        ).merge("query_id" => "q2")
        third = second.merge("query_id" => "q3", "timestamp" => base_time + 1, "events" => [event("view", "C")])

        rows = described_class.new(context).call([first, second, third])
        combined = Ltr::DatasetAggregation::DatasetBuilder::UserQueryAggregator.new(context).call(rows)

        expect(combined.first).to include(product_id: "A", impression_count: 2, bm25_name: 2, bm25_name_rank: 2, bm25_name_relative_score: 0.2)
      end
    end

    describe "a score named like the doc id field" do
      let(:context) { build_context(doc_id_field: "bm25_brand") }
      let(:record) do
        query_record(
          scores_by_doc: { "prodA" => { "bm25_brand" => 0.3, "bm25_name" => 0.9 } },
          events: [{ "action_name" => "view", "bm25_brand" => "prodA" }]
        )
      end

      it "keeps the doc id and leaves the score out" do
        expect(described_class.new(context).call([record]).to_a.first).to include(bm25_brand: "prodA")
      end

      it "counts only the kept scores in bm25_fields_matched" do
        expect(described_class.new(context).call([record]).to_a.first).to include(bm25_fields_matched: 1)
      end

      it "warns once, naming the feature" do
        allow(context.logger).to receive(:warn)

        described_class.new(context).call([record])

        expect(context.logger).to have_received(:warn).with(a_string_including("bm25_brand")).once
      end
    end

    describe "a feature named like a count column" do
      let(:context) { build_context }
      let(:record) do
        query_record(
          scores_by_doc: { "prodA" => { "bm25_name" => 0.9, "impression_count" => 99 } },
          events: [event("view", "prodA")]
        )
      end

      it "leaves the count at the gem's value" do
        expect(described_class.new(context).call([record]).to_a.first).to include(impression_count: 1)
      end

      it "warns once, naming the feature" do
        allow(context.logger).to receive(:warn)

        described_class.new(context).call([record])

        expect(context.logger).to have_received(:warn).with(a_string_including("impression_count")).once
      end
    end
  end
end
