# frozen_string_literal: true

# Builds typed dataframe columns from CSV rows.
# It picks integer, float or object types from a sample of rows.

class Ltr::Data::Csv
  # Collects CSV rows into typed columns.
  # A column is an integer column, a float column or an object column.
  class TypedColumns
    # Plain decimals only. Float() also accepts hex (0x1A) and underscores (1_000), so those stay strings.
    NUMBER = /\A[-+]?(?:\d+(?:\.\d+)?|\.\d+)(?:[eE][-+]?\d+)?\z/

    # `sniffed` is the sample of records that sets each column's starting type. With an empty sample every column starts as an integer column.
    # `text_columns` names columns that stay object columns even when every value is a number, such as ids with leading zeros.
    def initialize(header, sniffed, text_columns: [])
      @header = header
      @kind = header.each_with_index.map do |name, index|
        (!text_columns.include?(name) && sniffed.all? { |sniff| numeric_field?(sniff[index]) }) ? :int : :object
      end
      @numeric_indices = @kind.each_index.reject { |index| @kind[index] == :object }
      @object_indices = @kind.each_index.select { |index| @kind[index] == :object }
      @columns = Array.new(header.size) { [] }
      @row = 0

      sniffed.each { |record| append(record) }
    end

    # Adds one CSV record to the columns.
    # An integer column becomes a float column when a value is empty, "NaN" or not a whole number.
    # Raises InvalidDatasetError when a numeric column holds a non-numeric value.
    def append(record)
      @row += 1
      @object_indices.each { |index| @columns[index] << record[index] }

      @numeric_indices.each do |index|
        value = record[index]

        if missing?(value)
          @kind[index] = :float
          @columns[index] << Float::NAN
        elsif @kind[index] == :int && number?(value) && (whole = Integer(value, 10, exception: false))
          @columns[index] << whole
        else
          @kind[index] = :float
          @columns[index] << float_field!(value, index)
        end
      end
    end

    # Builds the dataframe from the collected columns.
    # Call it once, because it frees the raw column arrays.
    # An integer column that does not fit in 64 bits becomes a float column.
    def to_dataframe
      data = {}

      @header.each_with_index do |name, index|
        data[name] = vector(index)
        # Drop the raw array once the vector exists, so both copies are not held at once.
        @columns[index] = nil
      end

      Rover::DataFrame.new(data)
    end

    private

      def vector(index)
        case @kind[index]
        when :object then @columns[index]
        when :int then integer_vector(index)
        when :float then Numo::DFloat.cast(@columns[index])
        end
      end

      def integer_vector(index)
        Numo::Int64.cast(@columns[index])
      rescue RangeError
        Numo::DFloat.cast(@columns[index])
      end

      def numeric_field?(value)
        missing?(value) || number?(value)
      end

      def number?(value)
        value.strip.match?(NUMBER)
      end

      def missing?(value)
        value.nil? || value.empty? || value == NAN_TOKEN
      end

      def float_field!(value, index)
        return Float(value) if number?(value)

        raise Ltr::InvalidDatasetError,
          "Column #{@header[index].inspect} parsed as numeric from its first " \
          "#{TYPE_SNIFF_ROWS} rows but row #{@row} holds #{value.inspect}"
      end
  end
end
