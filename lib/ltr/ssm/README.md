# `lib/ltr/ssm`

Reads and writes optimized features and hyperparameters to AWS SSM Parameter Store, letting the optimization pipeline persist results that the training and inference paths can later reuse. Everything here lives in the `Ltr::Ssm::` namespace.

## Files

| File | Purpose |
|---|---|
| `loader.rb` | `Ltr::Ssm::Loader` fetches optimized features and hyperparameters from SSM Parameter Store, returning only the requested parameters. |
| `parameter_paths.rb` | `Ltr::Ssm::ParameterPaths::KEYS` lists the `ssm` config keys that the loader, saver and config validator use. `missing_value?` says which values may be an empty list. |
| `saver.rb` | `Ltr::Ssm::Saver` persists optimized features and hyperparameters to SSM Parameter Store with the `Intelligent-Tiering` tier so subsequent training runs can reuse them. |
