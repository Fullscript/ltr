# frozen_string_literal: true

# Reads the aggregated rows from the SQLite staging database into a row store.

class Ltr::DatasetAggregation::AggregatedSqliteLoader
  extend Ltr::Callable

  def initialize(staging, read_sql, context)
    @staging = staging
    @read_sql = read_sql
    @context = context
    methods = context.config.feature_engineering
    @request_feature_engineering = Ltr::DatasetAggregation::RequestFeatureEngineering.new(methods, reserved_names: context.reserved_feature_names) unless methods.blank?
  end

  # Runs the read SQL and returns the aggregated rows in a `Ltr::Data::RowStore`.
  # A score named like a column the gem writes is left out.
  # Raises `KeyError` if the read SQL has no column for one of the action counts.
  def call
    store = Ltr::Data::RowStore.new
    statement = staging.db.prepare(read_sql)

    begin
      statement.execute.each { |row| store.append(build_row(row)) }
    ensure
      statement.close
    end
    logger.info("Loaded #{store.length} aggregated rows with #{store.keys.length} columns")
    store
  end

  private

    attr_reader :staging, :read_sql, :context

    def build_row(row)
      user_query = row["user_query"]
      raw_scores = parse_scores(row["scores_json"])

      result = {
        :qid => row["qid"],
        :user_query => user_query,
        context.doc_id_field.to_sym => row["doc_id"],
        :query_length_tokens => Ltr::DatasetAggregation::DerivedFeatures.query_length_tokens(user_query),
        :original_position => row["original_position"],
      }

      context.count_columns.each { |column| result[column] = row.fetch(column.to_s) }
      columns = Ltr::DatasetAggregation::DerivedFeatures.score_columns(raw_scores) do |name, _|
        context.reserved_feature?(name)
      end
      @request_feature_engineering&.merge_columns!(columns, parse_generated_scores(row["generated_json"]))
      result.merge(columns)
    end

    def parse_scores(scores_json)
      return {} if scores_json.blank?

      parsed = JSON.parse(scores_json)
      return {} unless parsed.is_a?(Hash)

      parsed
    end

    def parse_generated_scores(generated_json)
      JSON.parse(generated_json, symbolize_names: true) if generated_json
    end

    def logger
      Ltr.config.logger
    end
end
