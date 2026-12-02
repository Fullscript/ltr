# `lib/ltr/configuration`

Loads, validates, and merges the gem's YAML pipeline configuration, and defines the global host-integration `Ltr::Configuration`. `Ltr::ConfigLoader` is the single source of truth consumed by every pipeline (dataset aggregation, optimization, training, deploy, inference), exposing typed accessors for each config section; `Ltr::Configuration` provides the swappable logger, S3 client, and error reporter hooks accessed via `Ltr.config`.

## Files

| File | Purpose |
|---|---|
| `config_loader.rb` | Loads the YAML config (with ERB evaluation), deep-merges an optional override file, validates it, and exposes typed accessors plus reload/save for the whole pipeline. |
| `config_validator.rb` | Validates a loaded config for type constraints and cross-field consistency (model, training, dataset_builder, evaluation, deploy, ssm), raising `Ltr::ConfigurationError`. It also warns for a key outside `KNOWN_KEYS`. `validate_aggregation!` holds the rules only aggregation needs (`conversion_rate_targets`, the `conversion_features` actions, and the column names from `additional_qid_fields` and the cascade actions). `validate!` does not call it. The UBI loaders call it when they start, so a config for logging events, training or deploying loads without rate targets. |
| `configuration.rb` | Global host-integration object (`Ltr.config`): supplies logger, S3 client, error reporter, project root, and OpenSearch connect options. Both builders are optional. The S3 builder runs each time the gem needs a client, so it should return a cached client. |
| `example_config.yml` | An example pipeline config that a host can copy as its base file. `ConfigLoader` does not load it unless a host passes its path. It defines model, training, features, evaluation, optimization, UBI loading, deploy, inference, and SSM settings. |
