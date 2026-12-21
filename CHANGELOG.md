# Changelog

## [Unreleased]

- CI now builds the API docs with `bundle exec rake yard` on the full bundle.
- **Breaking:** Optimization and training merge SSM hyperparameters over `model.hyperparameters`. Config-only keys remain, and SSM values win for matching keys.
- SQLite aggregation uses less peak disk space by storing document scores once and dropping the query matching index after computing the cascade cutoff. Dataset rows are unchanged.
- **Breaking:** Optimization and training use saved SSM hyperparameters only for keys in `optimization.hyperparameter_search_space`. Other keys come from `model.hyperparameters`.
- `ltr:optimize` omits unset (`null`) base hyperparameters when it saves the optimized values.
- Optimization and training warn when an ignored SSM hyperparameter differs from the config value and log how many were applied. When a tuned key is removed from the search space, its config value is used and the next optimize writes that value to SSM. Move any SSM value you want to keep outside the search space into `model.hyperparameters`.
- Feature selection and `ltr:train` also omit unset (`null`) base hyperparameters before training.
- **Breaking:** SSM values for keys outside `optimization.hyperparameter_search_space` are no longer used, so training can use different values than before.
- `ltr:optimize` logs and skips feature selection and hyperparameter trials with non-finite XGBoost position bias. It fails if no valid trial remains, or if the model on all features is invalid. `ltr:train` rejects a final booster with non-finite position bias before deployment.
- **Breaking:** Generated rank and relative-score training values are computed per logged request before cutoff and downsampling. Rebuild the modelling dataset with `ltr:aggregate` to use these values. Custom label transformers can see generated columns earlier. With `feature_engineering` set, a logged score named like a generated column, such as `bm25_page_rank`, is replaced by the computed value, or dropped if there is none.
- **Breaking:** `generated_json` is now a reserved name. Rename any `dataset_builder.additional_qid_fields` entry with that name.

## [0.2.0] - 2026-12-09

- **Breaking:** Aggregation now raises `Ltr::InvalidDatasetError` when it finds no data. It used to raise `ArgumentError`. A host that rescues `ArgumentError` must rescue `Ltr::InvalidDatasetError` instead. Both engines now log the same aggregation warnings.
- Both aggregation engines now write the dataset CSV columns in one fixed order. Added `Ltr::Data::RowStore#reorder_columns`.
- Serving accepts a boolean feature value as 1 or 0, the same as training.
- Rewrote `docs/inference.md` for readability. A new diagram shows how both backends score a request, and a worked example scores three items. Tables show how `Ltr::Inference::Base.call` picks a backend and where each feature value comes from. A glossary table defines the terms the page uses. A formula gives the longest wait for a timed-out SageMaker call, which is 3 seconds with the defaults. The page now also covers the `ArgumentError` for an unknown backend type and the AWS SDK retries on a timed-out call. The `Failures` section is now `Timeouts, retries and fallback`, and the links to it in `docs/errors.md` and `docs/run-on-aws.md` use the new anchor. Docs only. No behaviour change.
- Rewrote `ARCHITECTURE.md` for readability, with a diagram of how the pipelines pass data, and a diagram before a step table in the dataset, optimize, modelling and inference sections. The dataset steps are numbered. Tables list the entry points, the shared classes, the two inference backends and the external systems. It now covers `Ltr::PipelineTask`, `Ltr::OptionalDependency`, the `.serving.json` file that `ltr:aggregate` writes and deploy reads, and which classes read and write S3 and SSM. A glossary table at the top defines the terms the page uses, in the wording of `docs/glossary.md`. It also corrects two claims. The feature store is built inside `SagemakerDeployer` before packaging, not after the deploy. The `DatasetBuilder` steps do not use `Ltr::Callable`. Docs only. No behaviour change.
- Deleted `docs/model-files.md`. The serving file is described in `docs/features.md`, and the `model.tar.gz` file tree lives in `docs/run-on-aws.md` under `Train and deploy`. `docs/host-run-pipelines.md` gets a glossary table and no longer lists the feature store among the S3 objects. Docs only. No behaviour change.
- Rewrote `docs/aggregation-engines.md` to follow `docs/AGENTS.md`. A glossary table defines the terms the page uses, in the wording of `docs/glossary.md`. Tables show the engine comparison, the config keys and the `_source` fields. Rows for `Aggregation engine`, `SQLite` and `Staging folder` are added to `docs/glossary.md`. The links in `docs/errors.md` and `docs/labels-from-behavior.md` point at the page with no anchor. The link to the model package in `ARCHITECTURE.md` points at `docs/run-on-aws.md#train-and-deploy`, because `docs/model-files.md` no longer exists. Docs only. No behaviour change.
- Rewrote `docs/config.md` to follow the documentation rules. Corrected `ubi_data_loader.batch_size` to describe OpenSearch pages, not scrolling. Docs only. No behaviour change.
- Rewrote `docs/data-splits.md` to explain split assignment and selection. Docs only. No behaviour change.
- Deleted `docs/dataset-builder-steps.md`. Its facts live in `docs/labels-from-behavior.md`, `ARCHITECTURE.md` and `lib/ltr/dataset_aggregation/README.md`. Docs only. No behaviour change.
- Rewrote `docs/dataset-csv.md` to explain the dataset columns and reading rules. Docs only. No behaviour change.
- Rewrote `docs/dataset-enrichers.md` to explain how to add and use host-app features. Docs only. No behaviour change.
- Deleted `docs/host-run-pipelines.md`. The local model file behaviour is in `docs/inference.md`. Docs only. No behaviour change.
- Rewrote `docs/feature-selection.md` to explain the strategies and show a worked example. Docs only. No behaviour change.
- Rewrote `docs/labels-from-behavior.md` to explain label counts, smoothing and negatives. Docs only. No behaviour change.
- Deleted the public API page. Anything the docs tell a host to call, set or override is public. Docs only. No code change.
- Rewrote `docs/optimization.md` to explain trials, search ranges and saved values. Docs only. No behaviour change.
- Rewrote `docs/rake-tasks.md` to explain task order and config paths. Added the hyperparameter source rule to `docs/config.md`. Docs only. No behaviour change.
- Rewrote `docs/relevance-grades.md` to explain grade settings, percentile selection and comparisons across splits. Docs only. No behaviour change.
- Gave the Mermaid diagrams in `docs/` a shared neutral style, with green for results and grey for outside systems. Set the YARD Mermaid theme to match.
- Cut `docs/run-on-aws.md` to the steps needed to run on AWS. Removed costs, the demo OpenSearch domain, app integration, scheduled retraining, monitoring and rollback, teardown and troubleshooting. Docs only. No behaviour change.
- Cut `docs/run-locally.md` to the steps needed to rerank one search on a laptop. Removed timing details, internal explanations, the stored-feature table, extra next steps, some expected output and the Troubleshooting section. Docs only. No behaviour change.
- Rewrote the root `README.md` to follow `docs/AGENTS.md` and checked its claims against the code. Shortened the Installation, How it works and Quick start sections. Docs only. No behaviour change.
- Rewrote the overview of each `lib/ltr/` README and clarified its file descriptions. Corrected the dataset splits and split fallback, label transformer default, inference backend selection, deploy metric validation, deployment threshold and optional feature store descriptions. Docs only. No behaviour change.

## [0.1.0] - 2026-12-02

- First public release.
