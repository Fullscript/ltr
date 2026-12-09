# `lib/ltr/data/csv`

This directory builds typed columns for CSV datasets. It takes a header and records and returns a `Rover::DataFrame` with numeric or text columns. `Ltr::Data::Csv.read` uses `Ltr::Data::Csv::TypedColumns`.

## Files

| File | Purpose |
|---|---|
| `typed_columns.rb` | Chooses column types from sample rows and builds a dataframe from the records. Columns named in `text_columns:` stay as text. |
