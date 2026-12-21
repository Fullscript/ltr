# frozen_string_literal: true

# Fetches UBI queries in batches and stages them in the SQLite database.

class Ltr::DatasetAggregation::SqliteQueryStager
  def initialize(staging:, context:, batch_size:, logger:, fetch:)
    @staging = staging
    @context = context
    @batch_size = batch_size
    @logger = logger
    @fetch = fetch
    methods = context.config.feature_engineering
    @request_feature_engineering = Ltr::DatasetAggregation::RequestFeatureEngineering.new(methods, reserved_names: context.reserved_feature_names) unless methods.blank?
  end

  # Fetches the queries for the given query IDs in slices and stages one row per document that has scores and a hit ID.
  # Skips queries with a blank `user_query`, a blank query ID, no `scores` hash or no hit IDs.
  # Logs one warning with the count and the first query IDs of the queries with no hit IDs.
  # Logs one warning with the count of the repeated query IDs, and one with the count of the queries with no `scores`.
  # Only the first record of a query ID is staged. Later ones count as duplicates, even when the first has no hit IDs and is skipped.
  # Raises `ArgumentError` if nothing is staged and some queries were skipped for having no hit IDs, which means `hit_ids_field` is wrong.
  # Raises `Ltr::InvalidDatasetError` for a query with a `query_id` and a `user_query` where `query_attributes` or its `scores` is present and not a hash.
  # Logs the counts of the staged records and document rows when done.
  def stage_queries(query_ids)
    @counts = Hash.new(0)
    @missing_hit_ids_sample = []
    stage_slices(query_ids) unless query_ids.empty?

    Ltr::DatasetAggregation::SkippedQueries.report_duplicates(logger, @counts[:duplicates])
    Ltr::DatasetAggregation::SkippedQueries.report_without_scores(logger, @counts[:no_scores])
    report_missing_hit_ids
    logger.info("Staged #{@counts[:rows]} query-document rows from #{@counts[:records]} query records")
  end

  private

    attr_reader :staging, :context, :batch_size, :logger, :fetch

    def db
      staging.db
    end

    def insert_queries_sql
      columns = %w[query_id user_query timestamp doc_id original_position scores_json generated_json] + staging.qid_field_names
      placeholders = Array.new(columns.length, "?").join(", ")
      quoted = columns.map { |column| Ltr::DatasetAggregation::ColumnName.quote_column(column) }
      "INSERT INTO staged_queries (#{quoted.join(", ")}) VALUES (#{placeholders})"
    end

    def stage_slices(query_ids)
      claim = db.prepare("INSERT OR IGNORE INTO staged_query_ids (query_id, has_hit_ids) VALUES (?, ?)")
      insert = db.prepare(insert_queries_sql)

      query_ids.each_slice(batch_size).with_index(1) do |slice_query_ids, slice_number|
        logger.info("Queries slice #{slice_number}: requesting #{slice_query_ids.length} query IDs")
        stage_slice(slice_query_ids, claim, insert)
        logger.info("Queries slice #{slice_number}: #{@counts[:records]} records staged so far")
      end
    ensure
      claim&.close
      insert&.close
    end

    def stage_slice(slice_query_ids, claim, insert)
      search_after = nil

      loop do
        hits, search_after = fetch.call(slice_query_ids, search_after)
        break if hits.empty?

        db.transaction { hits.each { |query| stage_query_record(query, claim, insert) } }
        break unless search_after
      end
    end

    def stage_query_record(query, claim, insert)
      user_query = normalize_user_query(query["user_query"])
      return unless user_query

      query_id = query[context.query_id_field]
      return if query_id.blank?

      scores_by_doc = Ltr::DatasetAggregation::UbiQueryFields.scores_by_doc(query, query_id_field: context.query_id_field)
      if scores_by_doc.nil?
        @counts[:no_scores] += 1
        return
      end

      has_hit_ids = Ltr::DatasetAggregation::UbiQueryFields.hit_ids?(query, hit_ids_field: context.hit_ids_field)
      unless claim_query_id(query_id.to_s, has_hit_ids, claim)
        @counts[:duplicates] += 1
        return
      end

      unless has_hit_ids
        @counts[:missing_hit_ids] += 1
        @missing_hit_ids_sample << query_id if @missing_hit_ids_sample.length < Ltr::DatasetAggregation::MissingHitIds::SAMPLE_SIZE
        return
      end

      @counts[:records] += 1
      @counts[:rows] += insert_doc_rows(query, query_id.to_s, user_query, scores_by_doc, insert)
    end

    def normalize_user_query(user_query)
      return nil if user_query.nil?

      normalized = user_query.strip.downcase
      normalized.empty? ? nil : normalized
    end

    # The first record seen for a query_id wins. Later ones are duplicates.
    def claim_query_id(query_id, has_hit_ids, claim)
      claim.execute(query_id, has_hit_ids ? 1 : 0)
      !db.changes.zero?
    end

    def insert_doc_rows(query, query_id, user_query, scores_by_doc, insert)
      timestamp = query["timestamp"]&.to_s
      qid_field_values = context.additional_qid_fields.map do |field|
        Ltr::DatasetAggregation::UbiQueryFields.qid_field_value(query, field, query_id_field: context.query_id_field)
      end

      display_positions = Ltr::DatasetAggregation::DisplayPositions.for(
        query, hit_ids_field: context.hit_ids_field, query_id_field: context.query_id_field
      )
      generated_by_doc = @request_feature_engineering&.derive(scores_by_doc.slice(*display_positions.keys))
      display_positions.each do |doc_id, position|
        raw_scores = scores_by_doc[doc_id]
        generated = generated_by_doc&.[](doc_id)
        insert.execute([
          query_id,
          user_query,
          timestamp,
          doc_id.to_s,
          position,
          JSON.generate(raw_scores),
          generated && JSON.generate(generated),
          *qid_field_values,
        ])
      end

      display_positions.size
    end

    def report_missing_hit_ids
      Ltr::DatasetAggregation::MissingHitIds.report(
        logger, @counts[:missing_hit_ids], @missing_hit_ids_sample,
        kept: @counts[:records].positive?, hit_ids_field: context.hit_ids_field
      )
    end
end
