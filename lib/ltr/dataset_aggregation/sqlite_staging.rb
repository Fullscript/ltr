# frozen_string_literal: true

# Creates and manages the temporary SQLite database that holds the staged data.

class Ltr::DatasetAggregation::SqliteStaging
  DATABASE_FILENAME = "ubi.sqlite3"
  RUN_PREFIX = "ltr-aggregation-"

  DEFAULT_CACHE_SIZE_MB = 256
  DEFAULT_PAGE_SIZE = 8192

  TABLES = %w[
    staged_queries staged_events staged_query_ids
    agg_actions agg_cutoff agg_examined agg_shadowed_scores agg_qids agg_latest agg_summed
  ].freeze

  # The directory that holds the staging directory of each run.
  attr_reader :root

  # The directory of this run, created under `root`. `cleanup!` deletes it.
  attr_reader :path

  # Returns `staging_root` from the config, or the system temp directory if that is blank.
  # A relative `staging_root` is resolved against `Ltr.config.root`.
  def self.resolve_root(config)
    configured = config.dataset_aggregation.dig("staging_root")
    return Pathname.new(Dir.tmpdir) if configured.blank?

    pathname = Pathname.new(configured)
    pathname.absolute? ? pathname : Ltr.config.root.join(configured)
  end

  def initialize(context)
    @context = context
    @config = context.config
    @root = self.class.resolve_root(@config)
    FileUtils.mkdir_p(@root)
    @path = Pathname.new(Dir.mktmpdir(RUN_PREFIX, @root.to_s))
    logger.info("Sqlite staging database: #{db_path}")
  end

  # Returns the path of the SQLite file.
  def db_path
    path.join(DATABASE_FILENAME)
  end

  # Returns the open database connection.
  # It is opened on first use, with journaling and syncing off.
  def db
    @db ||= open_database
  end

  # Creates the tables that hold the staged queries, events and query IDs.
  # Raises if the tables already exist.
  def create_schema!
    db.execute_batch(<<~SQL)
      CREATE TABLE staged_queries (
        query_id TEXT NOT NULL,
        user_query TEXT NOT NULL,
        timestamp TEXT,
        doc_id TEXT NOT NULL,
        original_position INTEGER NOT NULL,
        scores_json TEXT NOT NULL,
        generated_json TEXT#{qid_field_columns}
      );

      CREATE TABLE staged_events (
        query_id TEXT NOT NULL,
        doc_id TEXT NOT NULL,
        action_name TEXT NOT NULL
      );

      CREATE TABLE staged_query_ids (query_id TEXT PRIMARY KEY, has_hit_ids INTEGER NOT NULL) WITHOUT ROWID;
    SQL
  end

  def qid_field_names
    context.additional_qid_fields
  end

  # Returns the size of the database file in bytes, or 0 if it does not exist.
  def staged_bytes
    db_path.exist? ? File.size(db_path) : 0
  end

  # Closes the database and deletes the staging directory.
  def cleanup!
    close_database
    FileUtils.remove_entry(path) if path.exist?
  end

  # Logs one error line with the phase, the error, the table counts and the database size.
  # For a `Ltr::SqliteError` it adds the failing statement.
  # If any of this raises a `StandardError`, it logs a shorter line instead of raising.
  def log_failure_diagnostics(phase, error)
    details = ["phase=#{phase}", "error=#{error.class}: #{error.message}"]
    details << "counts: #{table_counts}"
    details << "database: #{format_bytes(staged_bytes)}"
    details << "deleted: #{path}"
    details << "failing statement:\n#{error.statement}" if error.is_a?(Ltr::SqliteError) && error.statement

    logger.error("Sqlite aggregation failed -- #{details.join("; ")}")
  rescue => diagnostics_error
    logger.error("Sqlite aggregation failed during #{phase}; diagnostics unavailable (#{diagnostics_error.class})")
  end

  private

    attr_reader :context, :config

    def open_database
      Ltr::OptionalDependency.require!("sqlite3", feature: "the sqlite aggregation engine")
      database = SQLite3::Database.new(db_path.to_s, results_as_hash: true)
      database.execute_batch(pragmas)
      database
    end

    # The database is thrown away after each run, so crash safety is traded for write speed.
    # A negative cache_size is in KiB, a positive one is in pages.
    def pragmas
      <<~SQL
        PRAGMA page_size = #{page_size};
        PRAGMA journal_mode = OFF;
        PRAGMA synchronous = OFF;
        PRAGMA temp_store = FILE;
        PRAGMA cache_size = -#{cache_size_mb * 1024};
        PRAGMA temp_store_directory = #{Ltr::DatasetAggregation::ColumnName.quote_literal(path)};
      SQL
    end

    def page_size
      Integer(sqlite_settings["page_size"] || DEFAULT_PAGE_SIZE)
    end

    def cache_size_mb
      Integer(sqlite_settings["cache_size_mb"] || DEFAULT_CACHE_SIZE_MB)
    end

    def sqlite_settings
      config.dataset_aggregation["sqlite"] || {}
    end

    def qid_field_columns
      qid_field_names.map { |field| ",\n  #{Ltr::DatasetAggregation::ColumnName.quote_column(field)} TEXT" }.join
    end

    def close_database
      @db&.close unless @db&.closed?
      @db = nil
    rescue SQLite3::Exception
      @db = nil
    end

    def table_counts
      TABLES.filter_map do |table|
        count = begin
          db.get_first_value("SELECT count(*) FROM #{table}")
        rescue SQLite3::Exception
          nil
        end
        "#{table}=#{count}" if count
      end.join(", ").presence || "none"
    end

    def format_bytes(bytes)
      return "unknown" unless bytes

      units = ["B", "KB", "MB", "GB", "TB"]
      index = 0
      value = bytes.to_f
      while value >= 1024 && index < units.length - 1
        value /= 1024
        index += 1
      end
      "#{value.round(1)} #{units[index]}"
    end

    def logger
      Ltr.config.logger
    end
end
