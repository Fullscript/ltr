# `lib/ltr/support`

Small cross-cutting helpers used throughout the `Ltr::` namespace. These provide the `OptionalDependency` loader for gems only some features need, the `Callable` mixin that gives services their `.call(...)` entry point, the `PipelineResult` value object that pipelines return, the `PipelineTask` runner behind the rake tasks, and the gem version constant.

## Files

| File | Purpose |
|---|---|
| `callable.rb` | Mixin that lets a service be invoked as `Service.call(...)` instead of `Service.new(...).call`. |
| `optional_dependency.rb` | `OptionalDependency.require!` loads an optional gem when its feature runs. It raises `MissingDependencyError` naming the gem to add to the Gemfile. |
| `pipeline_task.rb` | Runs one pipeline for the `ltr:*` rake tasks: builds the config from the task arguments and `LTR_CONFIG` (one path is the whole config; `LTR_CONFIG` plus one argument is base + override; at least one is required), calls the pipeline, and logs a summary of its result. |
| `pipeline_result.rb` | Immutable value object returned by pipelines, carrying arbitrary result attributes. |
| `version.rb` | Defines the gem version constant `Ltr::VERSION`. |
