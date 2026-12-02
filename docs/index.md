# Documentation

## Guides

- [Run the pipelines locally](run-locally.md): train and use a model on a laptop with Docker. No AWS.
- [Run the pipelines on AWS](run-on-aws.md): use S3, SSM and a SageMaker endpoint.

## Concepts

- [Learning to rank](learning-to-rank.md): what the gem trains, how rows are grouped into queries, and why the work is split into three pipelines.
- [Training objective](training-objective.md): how LambdaMART weights its pairs, and why the labels need `ndcg_exp_gain: false`.
- [Data splits](data-splits.md): how queries are split, and which split each stage reads.
- [Optimization](optimization.md): how `ltr:optimize` picks the features and then the hyperparameters, and what it writes back.
- [Labels from behavior](labels-from-behavior.md): how clicks and purchases become `raw_label`, with cascade impressions, smoothing, negatives and `debug_mode`.
- [Glossary](glossary.md): short definitions of the terms the docs use.
- [Architecture](../ARCHITECTURE.md): how the gem is built inside.

## Using the gem

- [Host integration](host-integration.md): set up the host app, optional gems, `Ltr.configure`, the `Ltr::Ubi` loader, services and environment variables.
- [Run the pipelines from a host app](host-run-pipelines.md): AWS resources, pipeline calls from Ruby and deployment results.
- [Rake tasks](rake-tasks.md): run the pipelines on a schedule.
- [Inference](inference.md): rerank results with a trained model.
- [Dataset enrichers](dataset-enrichers.md): join host-app features into the dataset.
- [Label transformers](label-transformers.md): what label each built-in transformer writes, why `sqrt` is the default, why the per-query transformers make NDCG more sensitive to the order, and how to write your own.
- [Logging UBI documents](ubi-logging.md): log searches and user actions with `Ltr::Ubi`, including the keys it writes, how to rename them, the timestamps it accepts, and which actions to send.
- [Public API stability](public-api.md): the entry points that must not change, and the internal classes that may.

## Reference

- [Config](config.md)
- [Data contracts](data-contracts.md)
- [UBI documents](ubi-documents.md)
- [Modelling dataset CSV](dataset-csv.md)
- [Model and feature store files](model-files.md)
- [Metrics](metrics.md)
- [Relevance grades](relevance-grades.md)
- [Aggregation engines](aggregation-engines.md)
- [Dataset builder steps](dataset-builder-steps.md)
- [Feature selection](feature-selection.md)
- [Features](features.md)
- [Errors](errors.md)

## Contributing

- [Contributing](../CONTRIBUTING.md): set up the project and open a pull request.
- [Agent and contributor guide](../AGENTS.md): layout, conventions and testing rules.
- [Writing the docs](AGENTS.md): how a page under `docs/` is laid out and worded.
- [Changelog](../CHANGELOG.md): breaking changes and release notes.
- [Code map](../lib/ltr/README.md): what each folder under `lib/ltr/` holds. Most folders have their own `README.md`.
