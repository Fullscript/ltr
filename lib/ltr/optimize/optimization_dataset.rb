# frozen_string_literal: true

# Holds the dataframe, the split cache and the split names that the optimizers share.

class Ltr::Optimize::OptimizationDataset
  def initialize(df, config)
    raise ArgumentError, "df must be a dataframe" unless df.is_a?(Rover::DataFrame)

    @df = df
    @split_cache = Ltr::Data::SplitCache.new(df)
    @early_stopping_split = Ltr::Data::Splits.early_stopping_in(df, config)
    @optimization_split = Ltr::Data::Splits.optimization_in(df, config)
  end

  attr_reader :df, :split_cache, :early_stopping_split, :optimization_split
end
