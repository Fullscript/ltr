# `lib/ltr/configuration`

This directory loads pipeline configuration and holds host integration settings. It reads a YAML base file and an optional override and provides the merged settings to the pipelines. Callers use `Ltr::ConfigLoader` for pipeline settings and `Ltr.configure` for shared settings. The classes live in the `Ltr::` namespace.

## Files

| File | Purpose |
|---|---|
| `config_loader.rb` | Loads and validates YAML config after ERB evaluation. Deep merges an optional override, so an override can change a nested key without replacing its siblings. Provides accessors to read and save settings. |
| `config_validator.rb` | Validates config values and warns about unknown keys. Only the UBI loaders call `validate_aggregation!` for rules needed by aggregation. `validate!` does not call it, so a config for logging events, training or deploying loads without rate targets. |
| `configuration.rb` | Global host-integration object (`Ltr.config`): supplies logger, S3 client, error reporter, project root, and OpenSearch connect options. Both builders are optional. The S3 builder runs each time the gem needs a client, so it should return a cached client. |
| `example_config.yml` | An example pipeline config that a host can copy as its base file. `ConfigLoader` does not load it unless a host passes its path. It defines model, training, features, evaluation, optimization, UBI loading, deploy, inference, and SSM settings. |
