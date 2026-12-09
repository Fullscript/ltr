# `lib/ltr/errors`

This directory defines the gem's exception classes. The classes describe failures such as invalid configuration and failed deployment. Callers can rescue `Ltr::Error` to catch these errors. The classes live in the `Ltr::` namespace. The [Errors](../../../docs/errors.md) guide lists the errors that reach a host app.

## Files

| File | Purpose |
|---|---|
| `error.rb` | Base class (`< StandardError`) for the gem's own errors. |
| `configuration_error.rb` | Raised when the config is invalid (`ConfigValidator`), a `dataset_enricher` class can't be resolved, or a setting a stage needs is missing (for example `deploy.local_path` for `LocalDeployer`). |
| `invalid_dataset_error.rb` | Raised when a modelling dataset file is missing, has no header, lacks required columns, has a bad value in a typed column, or lacks the splits a role needs. |
| `deploy_error.rb` | Raised when a SageMaker endpoint update rolls back and the endpoint is `InService` on the old endpoint config. |
| `sqlite_error.rb` | Raised when the aggregation SQL in `SqliteAggregator` fails. Carries the failing `statement` and `error_code`. |
| `missing_dependency_error.rb` | Raised when a feature needs an optional gem that is missing from the host app's Gemfile or is outside its version limits. The message gives the Gemfile line to add. |
