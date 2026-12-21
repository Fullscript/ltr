# frozen_string_literal: true

# Checks that a name is safe to use as a SQL column and quotes SQL columns and literals.

module Ltr::DatasetAggregation::ColumnName
  SAFE = /\A[a-z_][a-z0-9_]*\z/

  # Columns the staging tables and the aggregation SQL already use.
  # `rn` and `positives` share a SELECT with the qid key columns.
  # `events` is not a column. A qid field of that name is read from the event list on `ruby` and from the raw query on `sqlite`.
  RESERVED = %w[
    query_id user_query timestamp doc_id original_position scores_json generated_json
    source_position first_source_position impression_count qid rowid rn positives events
  ].freeze

  class << self
    # Returns the name as a string if it is lowercase letters, digits and underscores, and does not start with a digit.
    # Raises `Ltr::ConfigurationError` if it is not, or if it is a reserved column.
    # A SQL keyword passes, because `quote_column` quotes every config-derived column in the SQL.
    # `kind` names the setting in the error message.
    def validate!(name, kind)
      identifier = name.to_s

      unless SAFE.match?(identifier)
        raise Ltr::ConfigurationError,
          "#{kind} '#{identifier}' is not a usable column name (expected #{SAFE.inspect})"
      end

      if RESERVED.include?(identifier)
        raise Ltr::ConfigurationError,
          "#{kind} '#{identifier}' collides with a reserved column (#{RESERVED.join(", ")})"
      end

      identifier
    end

    # Returns the name as a double-quoted SQL identifier, with each double quote doubled.
    def quote_column(name)
      "\"#{name.to_s.gsub('"', '""')}\""
    end

    # Returns the value as a single-quoted SQL string, with each single quote doubled.
    def quote_literal(value)
      "'#{value.to_s.gsub("'", "''")}'"
    end
  end
end
