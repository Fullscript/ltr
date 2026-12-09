# frozen_string_literal: true

# Stores dataset rows by column and keeps all columns the same length.

# Row store that keeps one array per column.
class Ltr::Data::RowStore
  # Builds a store from an array of row hashes.
  def self.from_rows(rows)
    store = new
    rows.each { |row| store.append(row) }
    store
  end

  # Builds an empty store.
  def initialize
    @columns = {}
    @row_count = 0
  end

  # Adds one row hash and returns the store.
  # Keys become symbols.
  # Columns the row does not mention are filled with nil.
  # A key that is new pads the earlier rows with nil.
  def append(row)
    row.each do |key, value|
      column = column_for(key)
      pad_column!(column) if column.length < @row_count
      column << value
    end

    @row_count += 1
    pad_all_columns!
    self
  end

  # Returns the number of rows.
  def length
    @row_count
  end

  # True when the store has no rows.
  def empty?
    @row_count.zero?
  end

  # Removes all rows and columns. It returns 0, not the store.
  def clear
    @columns.clear
    @row_count = 0
  end

  # Returns the column names as symbols.
  def keys
    @columns.keys
  end

  # Returns the first row as a hash, or nil when the store is empty.
  def first
    return nil if empty?

    row_at(0)
  end

  # Returns all values of one column.
  # An unknown column is created empty and returns an empty array, not nils.
  def pluck(key)
    column_for(key).first(@row_count)
  end

  # Returns the row at the index as a hash of column name to value.
  # An index past the last row gives a hash of nils.
  def row_at(index)
    @columns.transform_values { |values| values[index] }
  end

  # Yields each row as a hash.
  # Without a block it returns an enumerator.
  def each
    return enum_for(:each) unless block_given?

    (0...@row_count).each { |index| yield(row_at(index)) }
  end

  # Replaces or adds a column with a copy of `values` and returns the store.
  # Raises ArgumentError unless `values` has one entry per row.
  def set_column(key, values)
    raise ArgumentError, "Column length mismatch" if values.length != @row_count

    @columns[key.to_sym] = values.dup
    self
  end

  # Replaces each value of a column with the block result and returns the store.
  # The block gets the value and the row index.
  # An unknown column is created, and the block gets nil for each row.
  def update_column(key)
    column = column_for(key)
    pad_column!(column) if column.length < @row_count

    (0...@row_count).each do |index|
      column[index] = yield(column[index], index)
    end

    self
  end

  # Sets the given values on the row at the index and returns the store.
  # Columns are created and padded with nil when needed.
  # The index is not checked against the row count, so pass the index of an existing row.
  def merge_row(index, features)
    features.each do |key, value|
      column = column_for(key)
      pad_column!(column) if column.length <= index
      column[index] = value
    end

    self
  end

  # Removes a column and returns the store.
  def delete_column(key)
    @columns.delete(key.to_sym)
    self
  end

  # Puts the columns in the order of `keys` and returns the store.
  # Raises ArgumentError unless `keys` names each existing column once and nothing else.
  def reorder_columns(keys)
    keys = keys.map(&:to_sym)
    ordered_columns = @columns.slice(*keys)
    if ordered_columns.size != @columns.size || keys.size != ordered_columns.size
      current_keys = @columns.keys
      repeated = keys.tally.select { |_key, count| count > 1 }.keys
      unknown = keys - current_keys
      missing = current_keys - keys
      raise ArgumentError, "Cannot reorder columns. Repeated: #{repeated.inspect}. Unknown: #{unknown.inspect}. Missing: #{missing.inspect}"
    end

    @columns = ordered_columns
    self
  end

  # Adds a column filled with the default value when it does not exist, and returns the store.
  # A column that is too short is padded with the default.
  def add_column(key, default: nil)
    column = column_for(key)
    pad_column!(column, fill: default) if column.length < @row_count
    self
  end

  # Groups the rows by the block result and returns a hash of one store per key.
  # Without a block it returns an enumerator.
  def group_by
    return enum_for(:group_by) unless block_given?

    groups = {}
    (0...@row_count).each do |index|
      row = row_at(index)
      key = yield(row)
      (groups[key] ||= Ltr::Data::RowStore.new).append(row)
    end
    groups
  end

  # Returns a new store with the rows at the given indices, in that order.
  def select_indices(indices)
    selected = Ltr::Data::RowStore.new
    indices.each { |index| selected.append(row_at(index)) }
    selected
  end

  # Appends every row of another store and returns this store.
  def concat(other)
    other.each { |row| append(row) }
    self
  end

  # Returns the rows as an array of hashes.
  def to_a
    (0...@row_count).map { |index| row_at(index) }
  end

  # Returns the columns as a Rover dataframe.
  def to_dataframe
    Rover::DataFrame.new(@columns.transform_values { |values| values.first(@row_count) })
  end

  private

    def column_for(key)
      @columns[key.to_sym] ||= []
    end

    def pad_column!(column, fill: nil)
      while column.length < @row_count
        column << fill
      end
    end

    def pad_all_columns!
      @columns.each_value do |column|
        pad_column!(column) if column.length < @row_count
      end
    end
end
