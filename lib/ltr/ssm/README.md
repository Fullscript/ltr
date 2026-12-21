# `lib/ltr/ssm`

This directory reads and writes optimized settings in AWS Systems Manager (SSM) Parameter Store. It saves feature lists and hyperparameters from the config and loads requested values for other stages. Call `Ltr::Ssm::Saver.call` to save and `Ltr::Ssm::Loader.call` to load. The classes live in the `Ltr::Ssm::` namespace.

## Files

| File | Purpose |
|---|---|
| `hyperparameter_overrides.rb` | `Ltr::Ssm::HyperparameterOverrides.merge` applies SSM hyperparameters for searched keys over the config and warns about ignored values that differ. |
| `loader.rb` | `Ltr::Ssm::Loader` fetches optimized features and hyperparameters from SSM Parameter Store, returning only the requested parameters. |
| `parameter_paths.rb` | `Ltr::Ssm::ParameterPaths::KEYS` lists the `ssm` config keys that the loader, saver and config validator use. `missing_value?` says which values may be an empty list. |
| `saver.rb` | `Ltr::Ssm::Saver` persists optimized features and hyperparameters to SSM Parameter Store with the `Intelligent-Tiering` tier so subsequent training runs can reuse them. |
