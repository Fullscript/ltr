# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Sqlite aggregation parity", :opensearch, :sqlite3 do
  include_context "tmp_file_helper"

  let(:conversion_rate_targets) do
    [
      { "name" => "ctr", "numerator" => "view_count", "denominator" => "impression_count",
        "weight" => 1.0, "nu" => 1.0 },
      { "name" => "cvr", "numerator" => "purchase_count", "denominator" => "view_count",
        "weight" => 1.0, "nu" => 1.0, "allow_invariant_violation" => true },
      { "name" => "atcr", "numerator" => "add_to_cart_count", "weight" => 0.5, "nu" => 1.0 },
      { "name" => "wishlist", "numerator" => "add_to_wishlist_count", "weight" => 0.5, "nu" => 1.0 },
    ]
  end
  let(:additional_qid_fields) { [] }
  let(:batch_size) { 1 }
  let(:n_events) { 500 }
  let(:dataset_builder_overrides) { {} }
  let(:feature_engineering) { [] }
  let(:dataset_builder_settings) do
    {
      "additional_qid_fields" => additional_qid_fields,
      "conversion_rate_targets" => conversion_rate_targets,
      "min_documents_per_query" => 2,
      "should_shuffle_data" => true,
      "split_ratios" => { "train" => 0.5, "val" => 0.0, "test" => 0.5 },
    }.merge(dataset_builder_overrides)
  end
  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      seed: 123,
      debug_mode?: false,
      custom_filters: nil,
      dataset_aggregation: { "staging_root" => "staging", "sqlite" => {} },
      hit_ids_field: "query_response_hit_ids",
      query_id_field: "query_id",
      doc_id_field: "product_id",
      dataset_builder: dataset_builder_settings,
      config: { "dataset_builder" => dataset_builder_settings },
      label_transformer: nil,
      feature_engineering: feature_engineering,
      feature_transformations: {},
      ubi_data_loader: {
        "n_events" => n_events,
        "batch_size" => batch_size,
        "max_days_ago" => 30,
        "index" => { "queries" => "ubi_queries", "events" => "ubi_events" },
        "opensearch" => { "url" => "http://opensearch.example.com", "username" => nil, "password" => nil },
      }
    )
  end

  let(:query_documents) do
    [
      {
        "query_id" => "s1",
        "user_query" => "  Red Shoes ",
        "timestamp" => "2025-01-01T10:00:00Z",
        "query_attributes" => {
          "scores" => {
            "prodA" => { "bm25_name" => 1.0, "bm25_name_simple" => 0.5, "relevancy" => 5.0 },
            "prodBad" => {},
            "prodB" => { "bm25_name" => 0.4, "relevancy" => 3.0 },
            "prodC" => { "bm25_title" => 0.1 },
          },
        },
        "query_response_hit_ids" => %w[prodA prodBad prodB prodC],
      },
      {
        "query_id" => "s2",
        "user_query" => "red shoes",
        "timestamp" => "2025-01-02T09:00:00Z",
        "query_attributes" => {
          "scores" => {
            "prodA" => { "bm25_name" => 2.0, "relevancy" => 6.0, "popularity" => 7.0 },
            "prodB" => { "bm25_name" => 1.9 },
          },
        },
        "query_response_hit_ids" => %w[prodA prodB],
      },
      {
        "query_id" => "s3",
        "user_query" => "hats",
        "timestamp" => "2025-01-02T10:00:00Z",
        "query_attributes" => { "scores" => { "prodX" => { "bm25_title" => 2.0 } } },
        "query_response_hit_ids" => %w[prodX],
      },
      {
        "query_id" => "s4",
        "user_query" => "Boots",
        "timestamp" => "2025-01-03T08:00:00Z",
        "query_attributes" => {
          "scores" => {
            "prodD" => { "bm25_name" => 0.9 },
            "prodE" => { "bm25_name" => 0.2, "bm25_brand" => 0.3 },
          },
        },
        "query_response_hit_ids" => %w[prodD prodE],
      },
    ]
  end

  let(:ubi_events) do
    [
      event("s1", "prodA", "view"),
      event("s1", "prodA", "view"),
      event("s1", "prodB", "purchase"),
      event("s1", "prodBad", "view"),
      event("s1", "prodUnranked", "view"),
      event("s1", "prodA", "add_to_favorites"),
      event("s1", "prodA", nil),
      event("s2", "prodA", "add_to_cart"),
      event("s2", "prodA", "view"),
      event("s3", "prodX", "add_to_favorites"),
      event("s4", "prodE", "view"),
    ]
  end

  def event(query_id, doc_id, action_name)
    {
      "query_id" => query_id,
      "action_name" => action_name,
      "event_attributes" => { "product_id" => doc_id },
    }
  end

  let(:opensearch_client) { instance_double(OpenSearch::Client) }
  let(:searched_sources) { Hash.new { |sources, index| sources[index] = [] } }

  before do
    allow(Ltr.config).to receive(:opensearch_connect_options).and_return({})
    allow(OpenSearch::Client).to receive(:new).and_return(opensearch_client)
    allow(opensearch_client).to receive(:search) { |request = {}, **args| search(**request, **args) }
  end

  def search(index:, body:)
    searched_sources[index] << body[:_source]
    documents = (index == "ubi_events") ? filtered_events(body) : filtered_queries(body)
    page(documents, body)
  end

  def filtered_events(body)
    return ubi_events unless terms_filter(body, "action_name")

    actions = terms_values(body, "action_name")
    ubi_events.select { |event| actions.include?(event["action_name"]) }
  end

  def filtered_queries(body)
    ids = terms_values(body, "query_id").map(&:to_s)
    query_documents.select { |query| ids.include?(query["query_id"].to_s) }
  end

  def terms_filter(body, field)
    body.dig(:query, :bool, :filter).find { |clause| clause[:terms]&.stringify_keys&.key?(field) }
  end

  def terms_values(body, field)
    filter = terms_filter(body, field)
    raise "no terms filter on #{field.inspect} in #{body.inspect}" unless filter

    filter[:terms].stringify_keys[field]
  end

  def page(documents, body)
    offset = body[:search_after]&.first || 0
    source_fields = body[:_source]&.map(&:to_s)
    hits = documents[offset, body[:size]].to_a.each_with_index.map do |document, index|
      { "_source" => source_fields ? document.slice(*source_fields) : document, "sort" => [offset + index + 1] }
    end

    { "hits" => { "hits" => hits } }
  end

  def ruby_engine_inputs
    loaded = Ltr::DatasetAggregation::UbiDataLoader.call(config)
    [loaded[:queries], loaded[:events]]
  end

  def ruby_engine_rows
    context = Ltr::DatasetAggregation::DatasetBuilder::Context.build(config)
    joined = Ltr::DatasetAggregation::DatasetBuilder::UbiJoiner.new(context).call(*ruby_engine_inputs)
    per_session = Ltr::DatasetAggregation::DatasetBuilder::QueryAggregator.new(context).call(joined)
    aggregated = Ltr::DatasetAggregation::DatasetBuilder::UserQueryAggregator.new(context).call(per_session)
    return aggregated unless context.negative_downsample_ratio

    Ltr::DatasetAggregation::DatasetBuilder::NegativeDownsampler.new(context).call(aggregated)
  end

  def sqlite_engine_rows
    context = Ltr::DatasetAggregation::DatasetBuilder::Context.build(config)
    staging = Ltr::DatasetAggregation::SqliteStaging.new(context)
    Ltr::DatasetAggregation::SqliteUbiDataLoader.call(config, staging, context)
    read_sql = Ltr::DatasetAggregation::SqliteAggregator.call(config, staging, context)

    Ltr::DatasetAggregation::AggregatedSqliteLoader.call(staging, read_sql, context)
  ensure
    staging&.cleanup!
  end

  let(:oracle) { ruby_engine_rows }
  let(:subject_engine) { sqlite_engine_rows }

  def finalize(aggregate)
    context = Ltr::DatasetAggregation::DatasetBuilder::Context.build(config)
    Ltr::DatasetAggregation::DatasetFinalizer.call(context, aggregate)
  end

  def column(store, key)
    store.to_a.map { |row| row[key] }
  end

  it "produces the same rows, in the same order, column for column" do
    expect(subject_engine.to_a).to eq(oracle.to_a)
  end

  it "produces the same columns" do
    expect(subject_engine.keys).to match_array(oracle.keys)
  end

  it "omits a score no winning row carries" do
    expect(subject_engine.keys).not_to include(:bm25_name_simple)
    expect(oracle.keys).not_to include(:bm25_name_simple)
  end

  it "identifies each document by the configured doc id field" do
    expect(subject_engine.pluck(:product_id)).to eq(["prodA", "prodB", "prodD", "prodE"])
    expect(oracle.pluck(:product_id)).to eq(subject_engine.pluck(:product_id))
  end

  context "with one host feature that collides with nothing" do
    let(:query_documents) do
      [
        {
          "query_id" => "s1",
          "user_query" => "red shoes",
          "timestamp" => "2025-01-01T10:00:00Z",
          "query_attributes" => { "scores" => { "prodA" => { "popularity" => 5.0 }, "prodB" => { "popularity" => 3.0 } } },
          "query_response_hit_ids" => %w[prodA prodB],
        },
      ]
    end
    let(:ubi_events) { [event("s1", "prodA", "view")] }
    let(:reserved_feature_names) { Ltr::DatasetAggregation::DatasetBuilder::Context.build(config).reserved_feature_names }

    { "ruby" => :oracle, "sqlite" => :subject_engine }.each do |engine_name, engine|
      it "writes only reserved columns besides the host feature on the #{engine_name} engine" do
        gem_written = send(engine).keys - [:popularity]

        expect(gem_written.to_set).to be_subset(reserved_feature_names)
      end
    end
  end

  describe "what both engines share beyond the rows" do
    it "has no count column for an action no rate target names, in both engines" do
      expect(oracle.keys).not_to include(:add_to_favorites_count)
      expect(subject_engine.keys).not_to include(:add_to_favorites_count)
    end

    it "emits a zero-filled count column for a configured action that never occurred, in both engines" do
      expect(column(oracle, :add_to_wishlist_count)).to eq([0, 0, 0, 0])
      expect(column(subject_engine, :add_to_wishlist_count)).to eq([0, 0, 0, 0])
    end

    it "warns once per engine, at finalizing, about the action that never occurred" do
      allow(Ltr.config.logger).to receive(:warn)

      finalize(oracle)
      finalize(subject_engine)

      expect(Ltr.config.logger).to have_received(:warn)
        .with("conversion_rate_targets['wishlist']: no row has a positive add_to_wishlist_count").twice
      expect(Ltr.config.logger).not_to have_received(:warn).with(/not found|defaulting/)
    end

    context "when the only add_to_cart event is on a document the query did not rank" do
      let(:ubi_events) { super().map { |event| (event["action_name"] == "add_to_cart") ? event.merge("event_attributes" => { "product_id" => "prodUnranked" }) : event } }
      let(:warning) { "conversion_rate_targets['atcr']: no row has a positive add_to_cart_count" }

      before { allow(Ltr.config.logger).to receive(:warn) }

      { "ruby" => :oracle, "sqlite" => :subject_engine }.each do |engine_name, engine|
        it "warns once about add_to_cart_count after aggregation on the #{engine_name} engine" do
          finalize(public_send(engine))

          expect(Ltr.config.logger).to have_received(:warn).with(warning).once
          expect(Ltr.config.logger).not_to have_received(:warn).with(/not found|defaulting/)
        end
      end
    end

    context "when a query record has no scores" do
      let(:query_documents) { super().map { |query| (query["query_id"] == "s4") ? query.merge("query_attributes" => {}) : query } }

      before { allow(Ltr.config.logger).to receive(:warn) }

      { "ruby" => :oracle, "sqlite" => :subject_engine }.each do |engine_name, engine|
        it "warns about a record with no scores on the #{engine_name} engine" do
          public_send(engine)

          expect(Ltr.config.logger).to have_received(:warn).with("Skipped 1 ubi_queries record(s) with no `scores`").once
        end
      end
    end

    context "when a record with no scores is referenced only by an event with no document id" do
      let(:query_documents) do
        super() + [{ "query_id" => "sx", "user_query" => "blue hats", "timestamp" => "2025-01-01T10:00:00Z", "query_attributes" => {}, "query_response_hit_ids" => %w[prodA] }]
      end
      let(:ubi_events) { super() + [event("sx", nil, "view")] }

      before { allow(Ltr.config.logger).to receive(:warn) }

      { "ruby" => :oracle, "sqlite" => :subject_engine }.each do |engine_name, engine|
        it "does not warn about the scoreless record on the #{engine_name} engine" do
          public_send(engine)

          expect(Ltr.config.logger).not_to have_received(:warn).with(a_string_including("no `scores`"))
        end
      end
    end

    context "when an event belongs to a query that was filtered out" do
      let(:ubi_events) { super() + [event("ghost", "prodA", "view"), event("ghost", "prodB", "view"), event("ghost", "prodA", "scroll")] }

      before { allow(Ltr.config.logger).to receive(:info) }

      { "ruby" => :oracle, "sqlite" => :subject_engine }.each do |engine_name, engine|
        it "logs the same dropped-event count on the #{engine_name} engine" do
          public_send(engine)

          expect(Ltr.config.logger).to have_received(:info).with("Dropped 2 event(s) whose query is not in the query set").once
        end
      end
    end

    context "when a query record has no hit ids" do
      let(:query_documents) { super().map { |query| (query["query_id"] == "s4") ? query.merge("query_response_hit_ids" => []) : query } }

      before { allow(Ltr.config.logger).to receive(:info) }

      { "ruby" => :oracle, "sqlite" => :subject_engine }.each do |engine_name, engine|
        it "logs the events of that record as dropped on the #{engine_name} engine" do
          public_send(engine)

          expect(Ltr.config.logger).to have_received(:info).with("Dropped 1 event(s) whose query is not in the query set").once
        end
      end
    end

    context "when a query has a cascade event only for a document it did not rank" do
      let(:ubi_events) { super().map { |event| (event["query_id"] == "s3") ? event.merge("action_name" => "view", "event_attributes" => { "product_id" => "prodNone" }) : event } }

      it "numbers the query groups from 1 with no gaps, in both engines" do
        expect(column(oracle, :qid)).to eq([1, 1, 2, 2])
        expect(column(subject_engine, :qid)).to eq([1, 1, 2, 2])
      end
    end
  end

  describe "cascade examination" do
    it "drops documents below the deepest ranked position with a cascade action" do
      expect(subject_engine.pluck(:product_id)).not_to include("prodC")
    end

    it "credits an examined document with no event of its own" do
      row = subject_engine.to_a.find { |candidate| candidate[:product_id] == "prodD" }

      expect(row).to include(impression_count: 1, view_count: 0, purchase_count: 0, add_to_cart_count: 0)
    end

    it "ignores an event for a document the query did not rank, or ranked without scores" do
      expect(subject_engine.pluck(:product_id)).not_to include("prodUnranked", "prodBad")
    end

    it "contributes nothing for a session with no cascade action" do
      expect(subject_engine.pluck(:user_query)).not_to include("hats")
    end
  end

  describe "cross-session aggregation" do
    let(:prod_a) { subject_engine.to_a.first }
    let(:prod_b) { subject_engine.to_a[1] }

    it "binarizes each action per session before summing across sessions" do
      expect(prod_a).to include(impression_count: 2, view_count: 2, purchase_count: 0, add_to_cart_count: 1)
      expect(prod_b).to include(impression_count: 1, view_count: 0, purchase_count: 1, add_to_cart_count: 0)
    end

    it "takes every score, and the original position, from the most recent contributing session" do
      expect(prod_a).to include(bm25_name: 2.0, relevancy: 6.0, popularity: 7.0, original_position: 1)
      expect(prod_b).to include(bm25_name: 0.4, relevancy: 3.0, popularity: nil, original_position: 3)
    end

    it "derives query_length_tokens and bm25_fields_matched from the winning row" do
      expect(prod_a).to include(user_query: "red shoes", query_length_tokens: 2, bm25_fields_matched: 1)
      expect(subject_engine.to_a.last).to include(user_query: "boots", query_length_tokens: 1, bm25_fields_matched: 2)
    end

    it "keeps counts as integers" do
      expect(prod_a.slice(:impression_count, :view_count, :purchase_count, :add_to_cart_count).values)
        .to all(be_an(Integer))
    end
  end

  describe "the finalized dataset" do
    def columns(dataset)
      dataset.to_h.to_h { |name, vector|
        [name.to_sym, vector.to_a.map { |value| (value.is_a?(Float) && value.nan?) ? nil : value }]
      }
    end

    it "labels, encodes, aggregates behaviourally and splits identically" do
      expect(columns(finalize(subject_engine))).to eq(columns(finalize(oracle)))
    end

    it "writes the same columns in the same order on both engines" do
      expected = %w[
        qid user_query product_id query_length_tokens original_position
        view_count purchase_count add_to_cart_count add_to_wishlist_count
        bm25_brand bm25_name popularity relevancy bm25_fields_matched
        raw_label label split
      ]

      expect(finalize(oracle).keys).to eq(expected)
      expect(finalize(subject_engine).keys).to eq(expected)
    end

    context "with a text UBI score" do
      let(:query_documents) do
        super().map do |query|
          # s2 does not examine prodB, so s1 is the session that supplies its scores.
          scores = query.dig("query_attributes", "scores")
          scores["prodA"]["finish"] = "matte" if query["query_id"] == "s2"
          scores["prodB"]["finish"] = "gloss" if query["query_id"] == "s1"
          query
        end
      end

      { "ruby" => :oracle, "sqlite" => :subject_engine }.each do |engine_name, engine|
        it "puts its flags after the labels, in first-seen value order, on the #{engine_name} engine" do
          keys = finalize(public_send(engine)).keys

          expect(keys).not_to include("finish")
          expect(keys.each_cons(4).to_a).to include(%w[raw_label label finish_matte finish_gloss])
          expect(keys.index("finish_gloss")).to be < keys.index("split")
        end
      end
    end

    it "computes the same labels despite the always-present count columns" do
      expect(columns(finalize(subject_engine))[:raw_label])
        .to eq(columns(finalize(oracle))[:raw_label])
    end

    context "when a middle query group falls below min_documents_per_query" do
      let(:ubi_events) { super().map { |event| (event["query_id"] == "s3") ? event.merge("action_name" => "view", "event_attributes" => { "product_id" => "prodX" }) : event } }

      it "renumbers the kept query groups from 1 with no gaps, in both engines" do
        expect(column(oracle, :qid).uniq).to eq([1, 2, 3])
        expect(column(subject_engine, :qid).uniq).to eq([1, 2, 3])
        expect(finalize(oracle)[:qid].to_a.uniq.sort).to eq([1, 2])
        expect(finalize(subject_engine)[:qid].to_a.uniq.sort).to eq([1, 2])
      end
    end

    context "when a UBI score shares a name with a column the gem writes" do
      let(:cascade_cutoff) { true }
      let(:colliding_scores) { { "impression_count" => 99 } }
      let(:conversion_rate_targets) do
        [{ "name" => "ctr", "numerator" => "view_count", "denominator" => "impression_count", "weight" => 1.0, "nu" => 1.0 }]
      end
      let(:dataset_builder_overrides) do
        {
          "cascade_cutoff" => cascade_cutoff,
          "min_documents_per_query" => 1,
          "should_shuffle_data" => false,
          "split_ratios" => { "train" => 1.0, "val" => 0.0, "test" => 0.0 },
        }
      end
      let(:query_documents) do
        [["s1", "2025-01-01T10:00:00Z"], ["s2", "2025-01-02T10:00:00Z"]].map do |query_id, timestamp|
          {
            "query_id" => query_id,
            "user_query" => "shoes",
            "timestamp" => timestamp,
            "query_attributes" => {
              "scores" => {
                "a" => { "bm25_name" => 1.0 }.merge(colliding_scores),
                "b" => { "bm25_name" => 0.5 }.merge(colliding_scores),
                "c" => { "bm25_name" => 0.2 }.merge(colliding_scores),
              },
            },
            "query_response_hit_ids" => %w[a b c],
          }
        end
      end
      let(:ubi_events) { [event("s1", "a", "view"), event("s2", "b", "view")] }
      engines = { "ruby" => -> { oracle }, "sqlite" => -> { subject_engine } }

      def rows_by_doc(store)
        store.to_a.index_by { |row| row[:product_id] }
      end

      def labels_by_doc(aggregate)
        dataset = finalize(aggregate)
        dataset[:product_id].to_a.zip(dataset[:label].to_a).to_h
      end

      def label_creator_impressions
        seen = []
        allow(Ltr::DatasetAggregation::DatasetBuilder::LabelCreator).to receive(:new).and_wrap_original do |original, *args|
          original.call(*args).tap do |creator|
            allow(creator).to receive(:call).and_wrap_original do |call, data|
              seen.concat(data.pluck(:impression_count))
              call.call(data)
            end
          end
        end
        seen
      end

      [true, false].each do |cutoff|
        context "with cascade_cutoff #{cutoff ? "on" : "off"}" do
          let(:cascade_cutoff) { cutoff }
          let(:expected_counts) do
            counts = { "a" => { impression_count: 2, view_count: 1 }, "b" => { impression_count: 1, view_count: 1 } }
            cutoff ? counts : counts.merge("c" => { impression_count: 0, view_count: 0 })
          end

          engines.each do |engine_name, engine|
            it "keeps the gem's counts over an impression_count score on the #{engine_name} engine", :aggregate_failures do
              rows = rows_by_doc(instance_exec(&engine))

              expect(rows.keys).to eq(expected_counts.keys)
              expected_counts.each { |doc, counts| expect(rows.fetch(doc)).to include(counts) }
              expect(rows.values).to all(include(bm25_name: be_a(Float)))
            end

            it "never hands LabelCreator a zero-impression row on the #{engine_name} engine", :aggregate_failures do
              impressions = label_creator_impressions

              finalize(instance_exec(&engine))

              expect(impressions).to contain_exactly(2, 1)
            end
          end

          it "labels the unexamined document 0.0 and the examined ones above it in both engines", :aggregate_failures do
            engines.each_value do |engine|
              labels = labels_by_doc(instance_exec(&engine))

              expect(labels.keys).to eq(expected_counts.keys)
              expect(labels.values_at("a", "b")).to all(be > 0.0)
              expect(labels["c"]).to eq(0.0) unless cutoff
            end
          end
        end
      end

      context "with a view_count score" do
        let(:colliding_scores) { { "view_count" => 7 } }

        engines.each do |engine_name, engine|
          it "keeps the gem's view_count on the #{engine_name} engine" do
            rows = rows_by_doc(instance_exec(&engine))

            expect(rows.transform_values { |row| row[:view_count] }).to eq("a" => 1, "b" => 1)
          end
        end
      end

      context "with scores named qid and original_position" do
        let(:colliding_scores) { { "qid" => 42, "original_position" => 9 } }

        engines.each do |engine_name, engine|
          it "keeps the gem's qid and original_position on the #{engine_name} engine" do
            rows = rows_by_doc(instance_exec(&engine))

            expect(rows.transform_values { |row| row.values_at(:qid, :original_position) })
              .to eq("a" => [1, 1], "b" => [1, 2])
          end
        end
      end

      {
        "query_length_tokens" => [{ "query_length_tokens" => 9 }, :query_length_tokens, 1],
        "bm25_fields_matched" => [{ "bm25_fields_matched" => 9 }, :bm25_fields_matched, 1],
        "user_query" => [{ "user_query" => "hats" }, :user_query, "shoes"],
        "the doc id field" => [{ "product_id" => "zzz" }, :product_id, nil],
      }.each do |name, (scores, column, expected)|
        context "with a score named like #{name}" do
          let(:colliding_scores) { scores }

          engines.each do |engine_name, engine|
            it "keeps the gem's value on the #{engine_name} engine" do
              rows = rows_by_doc(instance_exec(&engine))

              expect(rows.keys).to eq(%w[a b])
              rows.each { |doc, row| expect(row[column]).to eq(expected || doc) }
            end
          end
        end
      end

      context "with a score named timestamp" do
        let(:colliding_scores) { { "timestamp" => "2030-01-01T00:00:00Z" } }

        engines.each do |engine_name, engine|
          it "leaves the score out of the rows on the #{engine_name} engine" do
            expect(instance_exec(&engine).keys).not_to include(:timestamp)
          end
        end
      end

      context "when the scores that collide are logged" do
        let(:colliding_scores) { { "impression_count" => 99, "view_count" => 7, "qid" => 3 } }
        let(:warning) { a_string_including("impression_count", "qid", "view_count") }

        before { allow(Ltr.config.logger).to receive(:warn) }

        engines.each do |engine_name, engine|
          it "warns once, naming every dropped score, on the #{engine_name} engine" do
            instance_exec(&engine)

            expect(Ltr.config.logger).to have_received(:warn).with(warning).once
          end
        end
      end

      context "when only the older session logs the colliding score" do
        let(:query_documents) do
          super().map do |query|
            next query if query["query_id"] == "s1"

            query.merge("query_attributes" => { "scores" => %w[a b c].index_with { |_doc| { "bm25_name" => 1.0 } } })
          end
        end

        before { allow(Ltr.config.logger).to receive(:warn) }

        engines.each do |engine_name, engine|
          it "still warns once on the #{engine_name} engine" do
            instance_exec(&engine)

            expect(Ltr.config.logger).to have_received(:warn).with(a_string_including("impression_count")).once
          end
        end
      end

      { "a nil" => nil, "a hash" => { "x" => 1 }, "an array" => [1] }.each do |kind, value|
        context "with #{kind} reserved-name score" do
          let(:colliding_scores) { { "impression_count" => value } }

          before { allow(Ltr.config.logger).to receive(:warn) }

          engines.each do |engine_name, engine|
            it "does not warn about #{kind} reserved-name score on the #{engine_name} engine" do
              instance_exec(&engine)

              expect(Ltr.config.logger).not_to have_received(:warn)
            end
          end
        end
      end

      context "with a boolean reserved-name score" do
        let(:colliding_scores) { { "impression_count" => true } }

        before { allow(Ltr.config.logger).to receive(:warn) }

        engines.each do |engine_name, engine|
          it "warns about a boolean reserved-name score on the #{engine_name} engine" do
            instance_exec(&engine)

            expect(Ltr.config.logger).to have_received(:warn).with(a_string_including("impression_count")).once
          end
        end
      end

      context "with no colliding score" do
        let(:colliding_scores) { { "popularity" => 5.0 } }

        before { allow(Ltr.config.logger).to receive(:warn) }

        engines.each do |engine_name, engine|
          it "warns about nothing and keeps the score on the #{engine_name} engine" do
            rows = rows_by_doc(instance_exec(&engine))

            expect(Ltr.config.logger).not_to have_received(:warn)
            expect(rows.values).to all(include(popularity: 5.0))
            expect(rows.transform_values { |row| row[:impression_count] }).to eq("a" => 2, "b" => 1)
          end
        end
      end
    end
  end

  context "when contributing sessions share a timestamp" do
    let(:query_documents) do
      super().map { |query| query.merge("timestamp" => "2025-01-01T10:00:00Z") }
    end

    it "keeps the first staged session's scores, as max_by does" do
      expect(subject_engine.to_a.first).to include(bm25_name: 1.0, relevancy: 5.0)
      expect(subject_engine.to_a).to eq(oracle.to_a)
    end
  end

  context "when the queries index holds two records for one query_id, newest first" do
    let(:query_documents) do
      older = super().first.merge(
        "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 9.0 }, "prodB" => { "bm25_name" => 8.0 } } }
      )
      newest = super().first.merge("timestamp" => "2025-01-01T10:00:00.500Z")
      [newest, older] + super().drop(1)
    end

    it "keeps the first record in both engines, whatever the timestamp text" do
      expect(subject_engine.to_a.first).to include(bm25_name: 2.0, relevancy: 6.0)
      expect(subject_engine.to_a).to eq(oracle.to_a)
    end

    { "ruby" => :oracle, "sqlite" => :subject_engine }.each do |engine_name, engine|
      it "logs the same repeated query_id warning on the #{engine_name} engine" do
        allow(Ltr.config.logger).to receive(:warn)

        public_send(engine)

        expect(Ltr.config.logger).to have_received(:warn)
          .with("Skipped 1 ubi_queries record(s) repeating an already-seen query_id; kept the newest record for each").once
      end
    end
  end

  context "when query_ids have more than one record and the matches exceed the batch size" do
    let(:batch_size) { 3 }
    let(:query_documents) do
      older = {
        "timestamp" => "2024-12-01T10:00:00Z",
        "query_attributes" => { "scores" => { "prodOld" => { "bm25_name" => 9.0 } } },
        "query_response_hit_ids" => %w[prodOld],
      }
      super().flat_map { |query| %w[s1 s2 s3].include?(query["query_id"]) ? [query, query.merge(older)] : [query] }
    end
    let(:ubi_events) { super() + %w[s1 s2 s3].map { |query_id| event(query_id, "prodOld", "view") } }
    let(:loader_hits) { Ltr::DatasetAggregation::UbiDataLoader.call(config) }

    def ruby_engine_inputs
      loader_hits.values_at(:queries, :events)
    end

    it "loads every record of every query_id" do
      expect(loader_hits[:queries].pluck("query_id").tally).to eq("s1" => 2, "s2" => 2, "s3" => 2, "s4" => 1)
    end

    it "gives the ruby engine the same rows as the sqlite engine, from the newest record of each query_id" do
      expect(oracle.pluck(:product_id)).not_to include("prodOld")
      expect(subject_engine.to_a).to eq(oracle.to_a)
    end
  end

  context "when n_events cuts the fetch and non-cascade events come first" do
    let(:n_events) { 5 }
    let(:batch_size) { 2 }
    let(:ubi_events) do
      [
        event("s1", "prodA", "impression"),
        event("s1", "prodB", "impression"),
        event("ghost", "prodA", "view"),
        event("s1", "prodA", "scroll"),
      ] + super().insert(3, event("ghost", "prodB", "view"))
    end
    let(:loader_hits) { Ltr::DatasetAggregation::UbiDataLoader.call(config) }

    def ruby_engine_inputs
      loader_hits.values_at(:queries, :events)
    end

    before { allow(Ltr.config.logger).to receive(:info) }

    it "counts only cascade-action events in the ruby engine, as the sqlite engine does" do
      expect(loader_hits[:events].pluck("action_name")).to eq(%w[view view view purchase view])
    end

    it "gives both engines the same rows" do
      expect(subject_engine.to_a).to eq(oracle.to_a)
    end

    { "ruby" => :oracle, "sqlite" => :subject_engine }.each do |engine_name, engine|
      it "logs the same dropped-event count on the #{engine_name} engine" do
        public_send(engine)

        expect(Ltr.config.logger).to have_received(:info).with("Dropped 2 event(s) whose query is not in the query set").once
      end
    end
  end

  context "when an event carries an Integer doc id" do
    let(:query_documents) do
      super().map do |query|
        (query["query_id"] == "s3") ? query.merge("query_attributes" => { "scores" => { "12" => { "bm25_title" => 2.0 } } }, "query_response_hit_ids" => ["12"]) : query
      end
    end
    let(:ubi_events) { super().reject { |event| event["query_id"] == "s3" } + [event("s3", 12, "view")] }

    it "matches the event to the string score key in both engines" do
      expect(oracle.to_a).to include(a_hash_including(product_id: "12", view_count: 1))
      expect(subject_engine.to_a).to match_array(oracle.to_a)
    end
  end

  context "when query_response_hit_ids differs from the scores order" do
    let(:query_documents) do
      super().map { |query| (query["query_id"] == "s4") ? query.merge("query_response_hit_ids" => %w[prodE prodD]) : query }
    end

    it "positions and cuts off by the logged display order in both engines" do
      expect(subject_engine.pluck(:product_id)).to eq(["prodA", "prodB", "prodE"])
      expect(subject_engine.to_a.last).to include(original_position: 1)
      expect(subject_engine.to_a).to eq(oracle.to_a)
    end
  end

  context "when an event's doc id is a number" do
    let(:ubi_events) { super() + [event("s1", 12345, "view")] }
    let(:query_documents) do
      super().map do |query|
        next query unless query["query_id"] == "s1"

        query.merge(
          "query_attributes" => { "scores" => query.dig("query_attributes", "scores").merge("12345" => { "bm25_name" => 0.7 }) },
          "query_response_hit_ids" => query["query_response_hit_ids"] + ["12345"]
        )
      end
    end

    it "gives both engines the doc id as a string, with its scores" do
      expect(oracle.pluck(:product_id)).to include("12345")
      expect(oracle.to_a.find { |row| row[:product_id] == "12345" }).to include(view_count: 1, bm25_name: 0.7)
      expect(subject_engine.pluck(:product_id)).to include("12345")
      expect(subject_engine.to_a).to eq(oracle.to_a)
    end
  end

  context "when a contributing session has no timestamp" do
    let(:query_documents) { super().map { |query| (query["query_id"] == "s2") ? query.except("timestamp") : query } }

    it "loses the latest-scores tie-break to a session that has one, in both engines" do
      expect(oracle.to_a.first).to include(bm25_name: 1.0, relevancy: 5.0, bm25_name_simple: 0.5)
      expect(subject_engine.to_a.first).to include(bm25_name: 1.0, relevancy: 5.0, bm25_name_simple: 0.5)
      expect(subject_engine.to_a).to eq(oracle.to_a)
    end
  end

  [["empty", []], ["missing", nil]].each do |kind, hit_ids|
    context "when one query record has #{kind} hit ids" do
      let(:query_documents) do
        super().map do |query|
          next query unless query["query_id"] == "s4"

          hit_ids.nil? ? query.except("query_response_hit_ids") : query.merge("query_response_hit_ids" => hit_ids)
        end
      end

      it "skips that record in both engines and gives the same rows for the others" do
        expect(oracle.pluck(:product_id)).to eq(%w[prodA prodB])
        expect(subject_engine.to_a).to eq(oracle.to_a)
      end

      it "logs one summary line with the count and the query id in both engines" do
        allow(Ltr.config.logger).to receive(:warn)

        oracle
        subject_engine

        expect(Ltr.config.logger).to have_received(:warn)
          .with("Skipped 1 ubi_queries record(s) with no query_response_hit_ids (first: s4)").twice
      end
    end
  end

  context "when the newest record of a query_id has no hit ids and an older one has them" do
    let(:query_documents) do
      newest = super().first.merge("query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 9.0 } } }).except("query_response_hit_ids")
      [newest] + super()
    end

    it "drops that query_id in both engines instead of using the older record, and keeps the other query ids" do
      expect(subject_engine.pluck(:product_id)).to eq(%w[prodA prodD prodE])
      expect(subject_engine.to_a).to eq(oracle.to_a)
    end
  end

  context "when no query record has hit ids" do
    let(:query_documents) { super().map { |query| query.except("query_response_hit_ids") } }

    it "raises in both engines, because hit_ids_field is probably wrong" do
      expect { oracle }.to raise_error(ArgumentError, /\ANo ubi_queries record has query_response_hit_ids\. Check dataset_builder\.hit_ids_field\.\z/)
      expect { subject_engine }.to raise_error(ArgumentError, /\ANo ubi_queries record has query_response_hit_ids\. Check dataset_builder\.hit_ids_field\.\z/)
    end
  end

  context "when cascade_cutoff is off" do
    let(:dataset_builder_overrides) { { "cascade_cutoff" => false } }
    let(:query_documents) do
      super().map do |query|
        next query unless query["query_id"] == "s4"

        extra = %w[prodF prodG prodH].to_h { |doc_id| [doc_id, { "bm25_name" => 0.1 }] }
        query.merge(
          "query_attributes" => { "scores" => query.dig("query_attributes", "scores").merge(extra) },
          "query_response_hit_ids" => query["query_response_hit_ids"] + extra.keys
        )
      end
    end

    it "keeps the documents below the cutoff with zero impressions, identically in both engines" do
      expect(subject_engine.pluck(:product_id)).to eq(%w[prodA prodB prodC prodD prodE prodF prodG prodH])
      expect(column(subject_engine, :impression_count)).to eq([2, 1, 0, 1, 1, 0, 0, 0])
      expect(subject_engine.to_a).to eq(oracle.to_a)
    end

    it "takes an examined document's scores from a session that examined it" do
      prod_b = subject_engine.to_a[1]

      expect(prod_b).to include(impression_count: 1, bm25_name: 0.4, original_position: 3)
    end

    it "still contributes nothing for a session with no cascade action" do
      expect(subject_engine.pluck(:user_query)).not_to include("hats")
    end

    it "labels the negatives 0 and leaves the real rows' labels unchanged" do
      context = Ltr::DatasetAggregation::DatasetBuilder::Context.build(config)
      dataset = Ltr::DatasetAggregation::DatasetFinalizer.call(context, subject_engine)
      negatives = dataset[dataset[:product_id].in?(%w[prodC prodF prodG prodH])]

      expect(negatives[:raw_label].to_a).to all(eq(0))
      expect(negatives[:label].to_a).to all(eq(0))
      expect(dataset[:raw_label].to_a.count(&:positive?)).to eq(4)
    end

    it "finalizes identically" do
      context = Ltr::DatasetAggregation::DatasetBuilder::Context.build(config)
      finalize = ->(aggregate) {
        Ltr::DatasetAggregation::DatasetFinalizer.call(context, aggregate).to_h
          .to_h { |name, vector| [name.to_sym, vector.to_a.map { |value| (value.is_a?(Float) && value.nan?) ? nil : value }] }
      }

      expect(finalize.call(subject_engine)).to eq(finalize.call(oracle))
    end

    context "with a negative_downsample_ratio" do
      let(:dataset_builder_overrides) { { "cascade_cutoff" => false, "negative_downsample_ratio" => 0.5 } }

      it "keeps the same rows, negatives included, in both engines" do
        expect(subject_engine.to_a).to eq(oracle.to_a)
      end

      it "draws the boots negative from that group's pool" do
        boots = subject_engine.to_a.select { |row| row[:user_query] == "boots" && row[:impression_count].zero? }

        expect(boots.pluck(:product_id)).to all(satisfy { |id| %w[prodF prodG prodH].include?(id) })
      end
    end
  end

  describe "request features before and after finalization" do
    let(:feature_engineering) { %w[rank relative_score] }
    let(:shoes_fixture) { JSON.parse(File.read(File.expand_path("../../fixtures/feature_engineering.json", __dir__))).fetch("shoes_request") }

    def finalized_name_values(store)
      dataset = finalize(store)
      dataset[:product_id].to_a.zip(dataset[:bm25_name_rank].to_a, dataset[:bm25_name_relative_score].to_a).sort
    end

    def shoes_request(scores)
      {
        "query_id" => "s1",
        "user_query" => "shoes",
        "timestamp" => "2025-01-01T10:00:00Z",
        "query_response_hit_ids" => scores.keys,
        "query_attributes" => { "scores" => scores },
      }
    end

    def name_values(store)
      store.to_a.pluck(:product_id, :bm25_name_rank, :bm25_name_relative_score)
    end

    context "with a higher-scoring hit below the deepest action" do
      let(:query_documents) do
        scores = shoes_fixture.fetch("ids").zip(shoes_fixture.fetch("scores")).to_h.transform_values { |value| { "bm25_name" => value } }
        scores["P1"]["bm25_brand"] = "brand"
        scores["neg-b"]["bm25_brand"] = 5
        [shoes_request(scores)]
      end
      let(:ubi_events) { [event("s1", "P2", "view")] }
      let(:expected) { shoes_fixture.fetch("ids").zip(shoes_fixture.fetch("expected_rank"), shoes_fixture.fetch("expected_relative_score")) }

      [
        [{}, 2],
        [{ "cascade_cutoff" => false }, 4],
        [{ "cascade_cutoff" => false, "negative_downsample_ratio" => 0.5 }, 3],
      ].each do |settings, kept|
        context "with settings #{settings.inspect}" do
          let(:dataset_builder_overrides) { settings }

          it "keeps full-request values for the surviving docs" do
            expect(name_values(subject_engine)).to eq(expected.take(kept))
            expect(subject_engine.to_a).to eq(oracle.to_a)
            if kept < 4
              expect(subject_engine.keys).not_to include(:bm25_brand_rank, :bm25_brand_relative_score)
            end
          end

          context "with numeric scores in the final dataset" do
            let(:query_documents) do
              scores = shoes_fixture.fetch("ids").zip(shoes_fixture.fetch("scores")).to_h.transform_values { |value| { "bm25_name" => value } }
              [shoes_request(scores)]
            end

            { "ruby" => :oracle, "sqlite" => :subject_engine }.each do |engine_name, engine|
              it "preserves the full-request values in the #{engine_name} final dataset" do
                expect(finalized_name_values(public_send(engine))).to eq(expected.take(kept).sort)
              end
            end
          end
        end
      end
    end

    context "with the typeahead sampling settings" do
      let(:dataset_builder_overrides) { { "cascade_cutoff" => false, "negative_downsample_ratio" => 3 } }
      let(:query_documents) do
        scores = %w[P1 P2 n1 n2 n3 n4 n5 n6 n7 n8].index_with { { "bm25_name" => 2 } }
        scores["n2"] = { "bm25_name" => 10 }
        [shoes_request(scores)]
      end
      let(:ubi_events) { [event("s1", "P2", "view")] }
      let(:kept_ids) { %w[P1 P2 n1 n3 n4 n5 n7 n8] }

      it "keeps the same six negatives with values based on the dropped maximum" do
        expect(name_values(subject_engine)).to eq(kept_ids.map { |id| [id, 2, 0.2] })
        expect(subject_engine.to_a).to eq(oracle.to_a)
      end

      context "without configured methods" do
        let(:feature_engineering) { [] }

        it "keeps the same six negatives and adds no generated columns" do
          expect(subject_engine.pluck(:product_id)).to eq(kept_ids)
          expect(subject_engine.keys).not_to include(:bm25_name_rank, :bm25_name_relative_score)
          expect(subject_engine.to_a).to eq(oracle.to_a)
        end
      end
    end

    context "when the same document appears in two requests in a qid" do
      let(:additional_qid_fields) { ["query_type"] }
      let(:dataset_builder_overrides) { { "cascade_cutoff" => false } }
      let(:query_documents) { super().map { |query| query.merge("query_type" => "brand") } }

      it "uses the newest examined request and never borrows an older value" do
        expect(subject_engine.to_a.first).to include(qid: 1, product_id: "prodA", impression_count: 2,
          bm25_name: 2.0, bm25_name_rank: 1, bm25_name_relative_score: 1.0)
        expect(subject_engine.keys).not_to include(:bm25_name_simple_rank, :bm25_name_simple_relative_score)
        expect(subject_engine.to_a).to eq(oracle.to_a)
      end

      it "uses the examined request when the newer appearance is unexamined" do
        expect(subject_engine.to_a[1]).to include(qid: 1, product_id: "prodB", impression_count: 1,
          bm25_name: 0.4, bm25_name_rank: 2, bm25_name_relative_score: 0.4)
        expect(subject_engine.to_a).to eq(oracle.to_a)
      end

      { "ruby" => :oracle, "sqlite" => :subject_engine }.each do |engine_name, engine|
        it "preserves each winner's request values in the #{engine_name} final dataset" do
          values = finalized_name_values(public_send(engine)).to_h { |id, rank, relative| [id, [rank, relative]] }

          expect(values).to include("prodA" => [1, 1.0], "prodB" => [2, 0.4])
        end
      end

      context "with a timestamp tie" do
        let(:query_documents) { super().map { |query| query.merge("timestamp" => "2025-01-01T10:00:00Z") } }

        it "carries the first staged request's raw and generated scores" do
          expect(subject_engine.to_a.first).to include(product_id: "prodA", bm25_name: 1.0,
            bm25_name_simple: 0.5, bm25_name_simple_rank: 1, bm25_name_simple_relative_score: 1.0)
          expect(subject_engine.to_a).to eq(oracle.to_a)
        end
      end
    end
  end

  context "when a query group has 8 negatives and a cap of 2" do
    let(:dataset_builder_overrides) { { "cascade_cutoff" => false, "negative_downsample_ratio" => 1 } }
    let(:query_documents) do
      doc_ids = %w[prodP1 prodP2 prodN1 prodN2 prodN3 prodN4 prodN5 prodN6 prodN7 prodN8]
      [
        {
          "query_id" => "s1",
          "user_query" => "shoes",
          "timestamp" => "2025-01-01T10:00:00Z",
          "query_attributes" => { "scores" => doc_ids.to_h { |id| [id, { "bm25_name" => 1.0 }] } },
          "query_response_hit_ids" => doc_ids,
        },
      ]
    end
    let(:ubi_events) { [event("s1", "prodP1", "view"), event("s1", "prodP2", "view")] }

    it "keeps the same negative doc ids in both engines" do
      negative_ids = ->(store) { store.to_a.select { |row| row[:impression_count].zero? }.pluck(:product_id).sort }

      expect(negative_ids.call(subject_engine).length).to eq(2)
      expect(negative_ids.call(subject_engine)).to eq(negative_ids.call(oracle))
    end
  end

  context "when additional_qid_fields are configured" do
    let(:additional_qid_fields) { ["market"] }
    let(:query_documents) do
      [
        {
          "query_id" => "t1",
          "user_query" => "shoes",
          "market" => "uk",
          "timestamp" => "2025-02-01T10:00:00Z",
          "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 1.0 } } },
          "query_response_hit_ids" => %w[prodA],
        },
        {
          "query_id" => "t2",
          "user_query" => "shoes",
          "timestamp" => "2025-02-02T10:00:00Z",
          "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 1.5, "market" => "de" } } },
          "query_response_hit_ids" => %w[prodA],
        },
        {
          "query_id" => "t3",
          "user_query" => "hats",
          "timestamp" => "2025-02-03T10:00:00Z",
          "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 2.0 } } },
          "query_response_hit_ids" => %w[prodA],
        },
      ]
    end
    let(:ubi_events) do
      [
        event("t1", "prodA", "view"),
        event("t2", "prodA", "view"),
        event("t2", "prodA", "add_to_cart"),
        event("t3", "prodA", "purchase"),
      ]
    end

    it "groups by the whole qid key, resolving the field the same way" do
      expect(subject_engine.pluck(:qid)).to eq([1, 2, 3])
      expect(subject_engine.to_a).to eq(oracle.to_a)
    end

    it "keeps a query group whose field value is missing" do
      expect(subject_engine.pluck(:user_query)).to include("hats")
    end

    it "does not emit the field as a column of its own" do
      expect(column(subject_engine, :market)).to eq([nil, "de", nil])
      expect(column(oracle, :market)).to eq(column(subject_engine, :market))
    end

    context "when several query groups are missing the field" do
      let(:query_documents) do
        super().map do |query|
          scores = query.dig("query_attributes", "scores").transform_values { |doc_scores| doc_scores.except("market") }
          query.except("market").merge("query_attributes" => { "scores" => scores })
        end
      end

      it "groups NULL field values together and joins them back" do
        expect(subject_engine.pluck(:user_query)).to eq(["shoes", "hats"])
        expect(subject_engine.pluck(:qid)).to eq([1, 2])
        expect(subject_engine.to_a).to eq(oracle.to_a)
      end
    end
  end

  context "when negatives are downsampled and a record has no value for one of two additional_qid_fields" do
    let(:additional_qid_fields) { %w[market device] }
    let(:dataset_builder_overrides) { { "cascade_cutoff" => false, "negative_downsample_ratio" => 1 } }
    let(:doc_ids) { %w[prodP prodN1 prodN2 prodN3 prodN4 prodN5] }
    let(:query_documents) do
      [
        { "query_id" => "u1", "user_query" => "shoes", "market" => "uk", "device" => "web" },
        { "query_id" => "u2", "user_query" => "shoes", "market" => "uk" },
        { "query_id" => "u3", "user_query" => "shoes", "device" => "web" },
      ].map do |query|
        query.merge(
          "timestamp" => "2025-02-01T10:00:00Z",
          "query_attributes" => { "scores" => doc_ids.to_h { |id| [id, { "bm25_name" => 1.0 }] } },
          "query_response_hit_ids" => doc_ids
        )
      end
    end
    let(:ubi_events) { %w[u1 u2 u3].map { |query_id| event(query_id, "prodP", "view") } }

    it "keeps the same rows in both engines" do
      expect(subject_engine.to_a).to eq(oracle.to_a)
      expect(subject_engine.to_a.count { |row| row[:impression_count].zero? }).to eq(3)
    end
  end

  context "when a record has a string query_attributes" do
    let(:query_documents) { super().map { |query| (query["query_id"] == "s1") ? query.merge("query_attributes" => "{}") : query } }

    it "fails the run with the same error in both engines" do
      message = /query "s1".*query_attributes must be a hash, got String/

      expect { oracle }.to raise_error(Ltr::InvalidDatasetError, message)
      expect { subject_engine }.to raise_error(Ltr::InvalidDatasetError, message)
    end
  end

  context "when a record has a string scores" do
    let(:query_documents) do
      super().map { |query| (query["query_id"] == "s1") ? query.merge("query_attributes" => { "scores" => "{}" }) : query }
    end

    it "fails the run with the same error in both engines" do
      message = /query "s1".*query_attributes.scores must be a hash, got String/

      expect { oracle }.to raise_error(Ltr::InvalidDatasetError, message)
      expect { subject_engine }.to raise_error(Ltr::InvalidDatasetError, message)
    end
  end

  describe "the requested _source fields" do
    let(:additional_qid_fields) { ["market"] }
    let(:shared_sources) do
      {
        "ubi_queries" => [%w[query_id user_query query_attributes timestamp query_response_hit_ids market]],
        "ubi_events" => [%w[query_id action_name event_attributes]],
      }
    end

    { "ruby" => :ruby_engine_inputs, "sqlite" => :sqlite_engine_rows }.each do |engine_name, run_engine|
      it "are the shared list for each index on the #{engine_name} engine" do
        send(run_engine)

        expect(searched_sources.transform_values(&:uniq)).to eq(shared_sources)
      end
    end
  end

  describe "a name the aggregation cannot use" do
    let(:bad_names) do
      {
        "an uppercase qid field" => [{ "additional_qid_fields" => ["Market"] }, /additional_qid_fields 'Market' is not a usable column name/],
        "a reserved qid field" => [{ "additional_qid_fields" => ["positives"] }, /additional_qid_fields 'positives' collides with a reserved column/],
        "a repeated qid field" => [{ "additional_qid_fields" => %w[market market] }, /additional_qid_fields lists 'market' more than once/],
        "a qid field equal to a count column" => [{ "additional_qid_fields" => ["view_count"] }, /additional_qid_fields 'view_count' collides with the count column/],
        "a hyphenated action" => [
          { "conversion_rate_targets" => [{ "name" => "atc", "numerator" => "Add-To-Cart_count", "weight" => 1.0, "nu" => 1.0 }] },
          /dataset_builder.conversion_rate_targets cascade action column 'Add-To-Cart_count' is not a usable column name/,
        ],
      }
    end

    { "ruby" => :ruby_engine_inputs, "sqlite" => :sqlite_engine_rows }.each do |engine_name, run_engine|
      it "raises the same configuration error before any search on the #{engine_name} engine" do
        bad_names.each_value do |(overrides, message)|
          allow(config).to receive(:dataset_builder).and_return(dataset_builder_settings.merge(overrides))
          allow(config).to receive(:config).and_return({ "dataset_builder" => dataset_builder_settings.merge(overrides) })

          expect { send(run_engine) }.to raise_error(Ltr::ConfigurationError, message)
        end
        expect(opensearch_client).not_to have_received(:search)
      end
    end
  end

  context "when a qid field is a SQL keyword" do
    let(:additional_qid_fields) { ["order"] }
    let(:query_documents) do
      [
        {
          "query_id" => "t1", "user_query" => "shoes", "order" => "asc", "timestamp" => "2025-02-01T10:00:00Z",
          "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 1.0 } } },
          "query_response_hit_ids" => %w[prodA]
        },
        {
          "query_id" => "t2", "user_query" => "shoes", "order" => "desc", "timestamp" => "2025-02-02T10:00:00Z",
          "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 1.5 } } },
          "query_response_hit_ids" => %w[prodA]
        },
      ]
    end
    let(:ubi_events) { [event("t1", "prodA", "view"), event("t2", "prodA", "view")] }

    it "gives the same rows on both engines, with one query group for each value" do
      expect(subject_engine.to_a).to eq(oracle.to_a)
      expect(column(subject_engine, :qid).uniq.size).to eq(2)
    end
  end

  context "when a rate target names the action qid" do
    let(:conversion_rate_targets) do
      [{ "name" => "qidr", "numerator" => "qid_count", "denominator" => "impression_count", "weight" => 1.0, "nu" => 1.0 }]
    end
    let(:query_documents) do
      [
        {
          "query_id" => "t1", "user_query" => "shoes", "timestamp" => "2025-02-01T10:00:00Z",
          "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 1.0 }, "prodB" => { "bm25_name" => 0.5 } } },
          "query_response_hit_ids" => %w[prodA prodB]
        },
      ]
    end
    let(:ubi_events) { [event("t1", "prodA", "qid"), event("t1", "prodB", "impression")] }

    it "gives the same rows on both engines, with a count of the qid action" do
      expect(subject_engine.to_a).to eq(oracle.to_a)
      expect(column(subject_engine, :qid_count).sum).to eq(1)
    end
  end

  context "when a score is a boolean, nil, a hash or an array" do
    let(:query_documents) do
      [
        {
          "query_id" => "v1",
          "user_query" => "shoes",
          "timestamp" => "2025-02-01T10:00:00Z",
          "query_attributes" => {
            "scores" => {
              "prodA" => { "bm25_name" => 1.0, "bm25_title" => false, "bm25_flag" => true, "is_mobile" => true, "query_type" => "brand", "relevancy" => 5.0 },
              "prodB" => { "bm25_name" => false, "bm25_title" => 0.5, "is_mobile" => false, "rank_a" => { "x" => 1 }, "rank_b" => [1], "relevancy" => nil },
            },
          },
          "query_response_hit_ids" => %w[prodA prodB],
        },
      ]
    end
    let(:ubi_events) { [event("v1", "prodA", "view"), event("v1", "prodB", "view")] }

    it "turns a boolean into 1 or 0 on both engines, drops nil, hashes and arrays, and keeps text" do
      expect(subject_engine.length).to eq(2)
      expect(subject_engine.to_a).to eq(oracle.to_a)
      expect(column(subject_engine, :is_mobile)).to eq([1, 0])
      expect(column(oracle, :is_mobile)).to eq([1, 0])
      expect(column(subject_engine, :bm25_fields_matched)).to eq([2, 1])
      expect(subject_engine.keys).not_to include(:rank_a, :rank_b)
      expect(column(subject_engine, :query_type)).to eq(["brand", nil])
    end
  end

  context "when additional_qid_fields values are 1 and \"1\"" do
    let(:additional_qid_fields) { ["shard"] }
    let(:query_documents) do
      [
        {
          "query_id" => "w1", "user_query" => "shoes", "shard" => 1, "timestamp" => "2025-02-01T10:00:00Z",
          "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 1.0 } } },
          "query_response_hit_ids" => %w[prodA]
        },
        {
          "query_id" => "w2", "user_query" => "shoes", "shard" => "1", "timestamp" => "2025-02-02T10:00:00Z",
          "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 2.0 } } },
          "query_response_hit_ids" => %w[prodA]
        },
      ]
    end
    let(:ubi_events) { [event("w1", "prodA", "view"), event("w2", "prodA", "view")] }

    it "puts both queries in one qid group on both engines" do
      expect(subject_engine.length).to eq(1)
      expect(subject_engine.pluck(:bm25_name)).to eq([2.0])
      expect(subject_engine.to_a).to eq(oracle.to_a)
    end
  end

  context "when an event stores its query_id as an Integer and the query stores the text" do
    let(:query_documents) do
      [
        {
          "query_id" => "7", "user_query" => "shoes", "timestamp" => "2025-02-01T10:00:00Z",
          "query_attributes" => { "scores" => { "prodA" => { "bm25_name" => 1.0 } } },
          "query_response_hit_ids" => %w[prodA]
        },
      ]
    end
    let(:ubi_events) { [event(7, "prodA", "view")] }

    it "joins the event to the query on both engines" do
      expect(subject_engine.length).to eq(1)
      expect(column(subject_engine, :view_count)).to eq([1])
      expect(subject_engine.to_a).to eq(oracle.to_a)
    end
  end

  describe "when aggregation gives no rows" do
    let(:no_rows_message) { /Aggregation produced no rows/ }

    before { allow(config).to receive_messages(dataset_enricher: nil) }

    %w[ruby sqlite].each do |engine_name|
      context "with the #{engine_name} engine" do
        let(:dataset_builder_overrides) { { "aggregation_engine" => engine_name } }

        context "with no events" do
          let(:ubi_events) { [] }

          it "raises the no-rows error from the pipeline" do
            expect { Ltr::DatasetAggregation::DatasetPipeline.call(config) }.to raise_error(Ltr::InvalidDatasetError, no_rows_message)
          end
        end

        context "with events only on unranked documents" do
          let(:ubi_events) { super().map { |event| event.merge("event_attributes" => { "product_id" => "prodUnranked" }) } }

          it "raises the no-rows error from the pipeline" do
            expect { Ltr::DatasetAggregation::DatasetPipeline.call(config) }.to raise_error(Ltr::InvalidDatasetError, no_rows_message)
          end
        end

        context "with every user_query blank" do
          let(:query_documents) { super().map { |query| query.merge("user_query" => " ") } }

          it "raises the no-rows error from the pipeline" do
            expect { Ltr::DatasetAggregation::DatasetPipeline.call(config) }.to raise_error(Ltr::InvalidDatasetError, no_rows_message)
          end
        end
      end
    end
  end

  context "when no event has the configured doc id field" do
    let(:message) do
      "None of the 8 events has `event_attributes.sku`. " \
        "If your events store the document id under another field, set `dataset_builder.doc_id_field`."
    end

    before do
      allow(config).to receive_messages(doc_id_field: "sku", dataset_enricher: nil)
    end

    %w[ruby sqlite].each do |engine_name|
      context "with the #{engine_name} engine" do
        let(:dataset_builder_overrides) { { "aggregation_engine" => engine_name } }

        it "raises the doc id error from the pipeline" do
          expect { Ltr::DatasetAggregation::DatasetPipeline.call(config) }.to raise_error(ArgumentError, message)
        end
      end
    end
  end
end
