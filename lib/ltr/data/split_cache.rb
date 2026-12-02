# frozen_string_literal: true

# Caches the sorted rows and query group sizes of each dataset split.

class Ltr::Data::SplitCache
  # Takes the full dataset, with a `split` column.
  def initialize(df)
    @df = df
    @sorted = {}
    @groups = {}
  end

  # Returns the rows of the split sorted by query id.
  # The result is cached per split.
  def sorted(split)
    @sorted[split] ||= Ltr::Data::Dataframe.sorted_split(@df, split)
  end

  # Returns an array with the row count of each query id of the split, in sorted query id order.
  # The result is cached per split.
  def groups(split)
    @groups[split] ||= Ltr::Data::Dataframe.group_sizes(sorted(split)[:qid].to_a)
  end

  # Builds an XGBoost matrix for the split with the given features.
  # It reuses the cached sorted rows and group sizes. The matrix itself is built again on each call.
  def dmatrix(split, features)
    Ltr::Data::Dataframe.dmatrix_from_sorted(sorted(split), features, groups: groups(split))
  end
end
