# frozen_string_literal: true

# Runs the SQL statements that aggregate the staged queries and events in SQLite.

class Ltr::DatasetAggregation::SqliteAggregator
  extend Ltr::Callable

  SQL_TEMPLATE_PATH = File.expand_path("sql/aggregate.sqlite.sql.erb", __dir__)
  AGGREGATE_SELECT = "aggregate_select"
  # Splits the rendered template into named statements at each "-- STATEMENT: <name>" line.
  STATEMENT_PATTERN = /^-- STATEMENT: (\S+)[^\n]*\n(.*?)(?=^-- STATEMENT: |\z)/m

  def initialize(config, staging, context)
    @config = config
    @staging = staging
    @context = context
  end

  # Runs the statements of the SQL template in order, except `aggregate_select`.
  # Raises `ArgumentError` if no events or no queries are staged.
  # Raises `Ltr::SqliteError` if a statement fails.
  # Returns the `aggregate_select` statement as a string.
  def call
    assert_staged_data!
    warn_absent_cascade_actions!
    log_staged_counts
    report_orphan_events

    statements = render_statements
    read_sql = statements.delete(AGGREGATE_SELECT)

    define_negative_rank! if context.negative_downsample_ratio
    statements.each { |name, sql| execute!(name, sql) }
    warn_shadowed_scores!

    rows = db.get_first_value("SELECT count(*) FROM agg_summed")
    logger.info("Sqlite aggregation produced #{rows} aggregated rows (#{staging.staged_bytes} bytes staged)")

    read_sql
  end

  private

    attr_reader :config, :staging, :context

    def db
      staging.db
    end

    def assert_staged_data!
      if count_of("staged_events").zero?
        raise ArgumentError, "UBI events cannot be empty (no cascade-action events staged)"
      end

      if count_of("staged_queries").zero?
        raise ArgumentError, "UBI queries cannot be empty (no query documents staged)"
      end
    end

    def warn_absent_cascade_actions!
      present_actions = staged_action_counts.select { |_action, count| count > 0 }.keys
      Ltr::DatasetAggregation::CascadeActions.absent_column_warnings(context.conversion_rate_targets, present_actions)
        .each { |message| logger.warn(message) }
    end

    def warn_shadowed_scores!
      names = db.execute("SELECT name FROM agg_shadowed_scores").map { |row| row["name"] }
      logger.warn(Ltr::DatasetAggregation::CascadeActions.shadowed_scores_warning(names)) if names.any?
    end

    def staged_action_counts
      db.execute("SELECT action_name, count(*) AS count FROM staged_events GROUP BY action_name")
        .to_h { |row| [row["action_name"], row["count"]] }
    end

    def log_staged_counts
      logger.info("Aggregating #{count_of("staged_queries")} query-document rows and " \
        "#{count_of("staged_events")} event rows from #{count_of("staged_query_ids")} query records")
    end

    def report_orphan_events
      orphans = db.get_first_value(
        "SELECT count(*) FROM staged_events e WHERE NOT EXISTS (SELECT 1 FROM staged_query_ids q WHERE q.query_id = e.query_id AND q.has_hit_ids = 1)"
      ).to_i
      Ltr::DatasetAggregation::DroppedEvents.report_orphan_events(logger, orphans)
    end

    def count_of(table)
      db.get_first_value("SELECT count(*) FROM #{table}").to_i
    end

    def render_statements
      rendered = ERB.new(File.read(SQL_TEMPLATE_PATH), trim_mode: "-").result(template_binding)
      rendered.scan(STATEMENT_PATTERN).to_h { |name, sql| [name, sql.strip] }
    end

    # The locals below are the names that aggregate.sqlite.sql.erb reads.
    def template_binding
      action_columns = self.action_columns
      action_literals = self.action_literals
      qid_field_columns = self.qid_field_columns
      qid_key_columns = self.qid_key_columns
      qid_key_list = qid_key_columns.join(", ")
      join_condition = method(:join_condition).to_proc
      quote = Ltr::DatasetAggregation::ColumnName.method(:quote_literal)
      reserved_feature_literals = context.reserved_feature_names.map { |name| Ltr::DatasetAggregation::ColumnName.quote_literal(name.to_s) }.join(", ")
      cascade_cutoff = context.cascade_cutoff
      negative_downsample_ratio = context.negative_downsample_ratio&.then { |ratio| Float(ratio) }

      binding
    end

    def join_condition(left, right, with_doc_id)
      columns = qid_key_columns
      columns += ["doc_id"] if with_doc_id
      columns.map { |column| "#{left}.#{column} IS #{right}.#{column}" }.join(" AND ")
    end

    def qid_key_columns
      [quote_column("user_query")] + qid_field_columns
    end

    def qid_field_columns
      staging.qid_field_names.map { |field| quote_column(field) }
    end

    def action_columns
      @action_columns ||= context.cascade_actions.map { |action| [action.to_s, quote_column("#{action}_count")] }
    end

    # Every config-derived column in the SQL template is double-quoted, so a SQL keyword such as `order` is a usable name.
    def quote_column(name)
      Ltr::DatasetAggregation::ColumnName.quote_column(name)
    end

    def action_literals
      action_columns.map { |action, _column| Ltr::DatasetAggregation::ColumnName.quote_literal(action) }
        .join(", ")
    end

    def define_negative_rank!
      seed = Integer(context.random_seed)
      db.define_function("ltr_negative_rank") do |*args|
        *key_parts, doc_id = args
        rank = Ltr::DatasetAggregation::NegativeRank.for(seed, key_parts, doc_id)
        # SQLite turns a large Integer into a float. Fixed-width hex of the shifted rank sorts as text in the same order.
        format("%016x", rank + 2**63)
      end
    end

    def execute!(name, sql)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      db.execute_batch(sql)
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      logger.info("Sqlite aggregation stage #{name}: #{elapsed.round(2)}s")
    rescue SQLite3::Exception => error
      raise Ltr::SqliteError.new(
        "Sqlite aggregation failed at stage #{name}: #{error.message} (sqlite code #{error.code})",
        statement: sql,
        error_code: error.code
      )
    end

    def logger
      Ltr.config.logger
    end
end
