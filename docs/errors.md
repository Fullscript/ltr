# Errors

This page explains the gem's error classes and how it handles errors from other libraries.

## The gem's errors

`Ltr::Error` inherits from `StandardError`. The five classes below inherit from `Ltr::Error`, so a host app can rescue them all with `rescue Ltr::Error`.

The gem also raises `Ltr::Error` when `tar` exits unsuccessfully while packaging a model. Check that `tar` can write the archive. See [Train and deploy](run-on-aws.md#train-and-deploy).

| Class | When it is raised and what to do |
|---|---|
| `Ltr::ConfigurationError` | A config is invalid or a required setting, serving file or model metadata is missing. Check the config and the affected feature's instructions. See [Config](config.md) and [Feature transforms](features.md#feature-transforms). |
| `Ltr::DeployError` | A SageMaker endpoint fails to reach the expected state or serves an older config. Check the endpoint in SageMaker and correct the cause before deploying again. See [Run on AWS](run-on-aws.md#train-and-deploy). |
| `Ltr::InvalidDatasetError` | A dataset or a User Behavior Insights (UBI) query record is missing or malformed, or aggregation gives no rows. Correct the data or rebuild the dataset. See [Modelling dataset CSV](dataset-csv.md) and [UBI documents](ubi-documents.md). |
| `Ltr::MissingDependencyError` | A feature needs an optional gem that is missing or outside its supported versions. Add a supported version to the host app's Gemfile. See [Installation](../README.md#installation). |
| `Ltr::SqliteError` | A SQLite aggregation statement fails. Check its `statement` and `error_code` and the aggregation log. See [Aggregation engines](aggregation-engines.md). |

## Errors from other libraries

The table shows the errors the gem handles and what happens next.

| Source | Handling |
|---|---|
| UBI loaders | The loaders retry Faraday connection failures and timeouts. They also retry OpenSearch HTTP 5xx, 408 and 429 errors. After the retries fail, the last error reaches the host. Other OpenSearch errors reach the host without a retry. |
| Dataset on Amazon S3 | If the compressed file is missing, the gem tries the uncompressed file. A missing uncompressed file or another S3 error reaches the host. |
| Dataset serving file on S3 | A missing file becomes `Ltr::ConfigurationError`. Other S3 errors reach the host. |
| AWS Systems Manager Parameter Store (SSM) | If optimization cannot find its SSM hyperparameters, it uses the config values. Missing SSM parameters in training or deploy reach the host. |
| SageMaker | If SageMaker reports that the named endpoint already exists, the gem updates it. Other SageMaker service errors reach the host. |
| SQLite | An aggregation statement failure becomes `Ltr::SqliteError`. Other SQLite errors can reach the host. |
| Feature store deployment | The gem reports errors to the configured error reporter and raises them again. See [Host integration](host-integration.md). |

Other Ruby errors such as `ArgumentError` and `KeyError` can come from argument and config checks. Each feature's page describes its own checks.
