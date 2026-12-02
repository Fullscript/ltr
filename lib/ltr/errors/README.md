# `lib/ltr/errors`

The gem's own exception classes. Each one descends from `Ltr::Error`, so a host app can rescue the gem's own failures with that one class.

Not every error the gem raises is one of these. The [Errors](../../../docs/errors.md) guide lists the ones that escape as other classes.

## Files

| File | Purpose |
|---|---|
| `error.rb` | Base class (`< StandardError`) for the gem's own errors. |
| `configuration_error.rb` | Raised when the config is invalid (`ConfigValidator`), a `dataset_enricher` class can't be resolved, or a setting a stage needs is missing (for example `deploy.local_path` for `LocalDeployer`). |
| `invalid_dataset_error.rb` | Raised when a modelling dataset file is missing, has no header, lacks required columns, has a bad value in a typed column, or lacks the splits a role needs. |
| `deploy_error.rb` | Raised when a SageMaker endpoint update rolls back and the endpoint is `InService` on the old endpoint config. |
| `sqlite_error.rb` | Raised when the aggregation SQL in `SqliteAggregator` fails. Carries the failing `statement` and `error_code`. |
| `missing_dependency_error.rb` | Raised when a feature needs an optional gem that is missing from the host app's Gemfile or is outside its version limits. The message gives the Gemfile line to add. |
