# frozen_string_literal: true

# Provides dataframe helpers that sort rows by query and build XGBoost matrices.

# Helpers for dataframes that hold ranking data.
class Ltr::Data::Dataframe
  REJECTED_FEATURE_NAME_CHARACTERS = /[\[\]<]/

  class << self
    # Builds an XGBoost matrix from the rows of one split, sorted by query id.
    # Uses the train split by default.
    def dmatrix_from_dataframe(df, features, split: Ltr::Data::Splits::TRAIN)
      dmatrix_from_sorted(sorted_split(df, split), features)
    end

    # Builds an XGBoost matrix from rows that are already sorted by query id.
    # Pass groups to reuse known group sizes, otherwise they are computed from the qid column.
    # Raises `ArgumentError` naming each feature with `[`, `]` or `<` in its name, because XGBoost rejects it.
    def dmatrix_from_sorted(df_split, features, groups: nil)
      validate_feature_names!(features)
      dsplit = XGBoost::DMatrix.new(df_split[features], label: df_split[:label])
      dsplit.group = groups || group_sizes(df_split[:qid].to_a)
      dsplit
    end

    # Returns the rows of one split, sorted by the given column (qid by default).
    # Ties sort by `original_position` when the split has it. XGBoost reads each row's index in its group as its position when `lambdarank_unbiased` is true.
    def sorted_split(df, split_value, column: :qid)
      split_df = df[df[:split] == split_value]
      return sort_dataframe(split_df, column) unless split_df.include?(:original_position)

      sort_dataframe(split_df, column, tie_break: split_df[:original_position].to_a.map { |position| position_key(position) })
    end

    # Returns the dataframe sorted by one column.
    # Rows with equal values are ordered by `tie_break` when it is given, then keep their original order.
    # `tie_break` holds one comparable key per row.
    # It returns a new dataframe, or the same one when it is empty.
    def sort_dataframe(df, column, tie_break: nil)
      return df if df.empty?

      values = df[column].to_a
      # The index is part of the sort key because Ruby sort_by is not stable.
      indices = values.each_index.sort_by { |index| [values[index], *tie_break&.at(index), index] }
      columns = df.keys.index_with { |key| indices.map { |index| df[key][index] } }
      Rover::DataFrame.new(columns)
    end

    # Returns one [preds, labels] pair per query id, in the order the ids first appear.
    # The ids do not need to be sorted. Equal ids are grouped even when they are not next to each other.
    def group_by_qid(qids, preds, labels)
      qids.each_with_index.with_object({}) do |(qid, idx), groups|
        groups[qid] ||= { preds: [], labels: [] }
        groups[qid][:preds] << preds[idx]
        groups[qid][:labels] << labels[idx]
      end.values.map { |g| [g[:preds], g[:labels]] }
    end

    # Counts the rows in each run of equal query ids.
    # The ids must already be sorted so that equal ids sit next to each other.
    def group_sizes(qids)
      qids.chunk_while { |a, b| a == b }.map(&:size)
    end

    private

      def validate_feature_names!(features)
        rejected = features.map(&:to_s).grep(REJECTED_FEATURE_NAME_CHARACTERS)
        return if rejected.empty?

        raise ArgumentError,
          "XGBoost rejects feature names with [, ] or <. Rename or drop: #{rejected.join(", ")}. " \
          "A name from an enricher text column is `<column>_<value>`, so drop the column or bucket its values."
      end

      def position_key(position)
        (position.respond_to?(:nan?) && position.nan?) ? [1, 0] : [0, position]
      end
  end
end
