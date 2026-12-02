# frozen_string_literal: true

# Raised when a SQLite operation fails.
# Keeps the failed statement and error code.

class Ltr::SqliteError < Ltr::Error
  attr_reader :statement, :error_code

  def initialize(message, statement: nil, error_code: nil)
    @statement = statement
    @error_code = error_code
    super(message)
  end
end
