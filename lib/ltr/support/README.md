# `lib/ltr/support`

This directory provides helpers shared by the gem's pipelines. They load optional dependencies and run pipelines from rake task arguments. Call `Ltr::PipelineTask.call` to run a named pipeline. The classes and modules live in the `Ltr::` namespace.

## Files

| File | Purpose |
|---|---|
| `callable.rb` | Mixin that builds a service and calls it through `Service.call(...)`. |
| `optional_dependency.rb` | `OptionalDependency.require!` loads an optional gem when its feature runs. It raises `MissingDependencyError` naming the gem to add to the Gemfile. |
| `pipeline_task.rb` | Runs a pipeline for the `ltr:*` rake tasks. Builds the config from task arguments and `LTR_CONFIG` and logs the result. Without `LTR_CONFIG`, one argument is the base. With `LTR_CONFIG` set, it is the base and one argument is the override. Two arguments ignore `LTR_CONFIG`. It raises when no base path is available. |
| `pipeline_result.rb` | Immutable value object returned by pipelines, carrying arbitrary result attributes. |
| `version.rb` | Defines the gem version constant `Ltr::VERSION`. |
