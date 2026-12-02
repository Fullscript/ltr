# `lib/ltr/data/csv`

The column typing behind `Ltr::Data::Csv.read`. `Csv` does the I/O and hands records to `TypedColumns`, which decides each column's type as the file streams past and casts it once at the end.

## Files

| File | Purpose |
|---|---|
| `typed_columns.rb` | Per-column type state for one pass over a dataset: sniffs from the first rows whether each column is numeric or text (a `text_columns:` column always stays text), appends fields into one Ruby array per column, and casts each to `Numo::Int64`, `Numo::DFloat` or an object column on `to_dataframe`. |
