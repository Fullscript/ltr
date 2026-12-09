# Run the pipelines on AWS

This guide runs the pipelines with an OpenSearch cluster, Amazon S3, AWS Systems Manager Parameter Store and a SageMaker endpoint. It starts from the project in the [local guide](run-locally.md).

## Glossary

| Term | Meaning |
|---|---|
| Deploy | The last step of `ltr:train`, which saves the trained model so it can rerank searches. `deploy.enabled` sends it to a SageMaker endpoint when the metric passes `deploy.minimum_metric_value`. `deploy.local` saves it to `deploy.local_path` when the metric passes the same minimum. |
| Feature store | A table of feature-store values that deploy ships with the model when `feature_store.include_in_deployment` is `true`. Inference looks up a value in it by feature name and doc id, only when the request fields have no value for that feature. |
| Model package | The `model.tar.gz` file that the SageMaker deploy uploads to S3. It holds the model file as `xgboost-model.ubj` and the Python scoring code under `code/`. |
| S3 | Amazon S3, the AWS file storage service. It can hold the modelling CSV, the serving file and the model package. |
| SageMaker endpoint | The AWS SageMaker endpoint that the SageMaker deploy creates, named `<model.name>-endpoint`. `Ltr::Inference::SagemakerClient` sends it the payload and gets the scores back. |
| Serving file | The `<modelling_dataset_path without .csv>.serving.json` file that `ltr:aggregate` writes next to the modelling CSV. It holds the feature transform steps and the one-hot column names. Deploy copies both into the model file. |
| SSM | AWS Systems Manager Parameter Store. When `ssm.enabled` is `true`, the optimize pipeline writes its chosen features and hyperparameters there, and the modelling pipeline reads them. |
| UBI | User Behavior Insights, the query and event logs that the host app writes to OpenSearch. The shipped index names are `ubi_queries` and `ubi_events`. |

## Before you start

- Complete the [local guide](run-locally.md). Use its `ltr-demo` project, `Gemfile`, `Rakefile` and `config/ltr/base.yml`.
- Install and sign in to the [AWS CLI](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html). Check access with `aws sts get-caller-identity`.
- Use an AWS identity that can create the resources and policies below.
- Use an existing OpenSearch cluster with UBI data. The runner must be able to reach it.
- Install [GNU `tar`](https://www.gnu.org/software/tar/) on the runner. The train task uses it to build `model.tar.gz`. macOS and most Linux images already include a `tar`.
- The SageMaker container must be able to reach PyPI to install `code/requirements.txt`.
- Use a region in `Ltr::Deploy::SagemakerEndpoint::IMAGE_REGISTRY_ACCOUNTS`. For another region, set `deploy.image_uri` to a `sagemaker-xgboost` ECR image in that region and adjust the execution role's ECR resource.

## Set your variables

Run this from `ltr-demo`. Set `AWS_REGION` and `OPENSEARCH_USERNAME` first if their defaults do not suit your setup. Source `.ltr.env` in each new terminal.

```bash
export AWS_REGION="${AWS_REGION:-us-east-1}"
AWS_ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
cat > .ltr.env <<EOF
export AWS_REGION=$AWS_REGION
export AWS_DEFAULT_REGION=$AWS_REGION
export AWS_ACCOUNT_ID=$AWS_ACCOUNT_ID
export LTR_MODEL_NAME=ltr-demo
export LTR_ENDPOINT=ltr-demo-endpoint
export LTR_BUCKET=ltr-demo-$AWS_ACCOUNT_ID-$AWS_REGION
export LTR_ROLE_NAME=ltr-demo-sagemaker-execution
export LTR_ROLE_ARN=arn:aws:iam::$AWS_ACCOUNT_ID:role/ltr-demo-sagemaker-execution
export OPENSEARCH_USERNAME=${OPENSEARCH_USERNAME:-ltr_admin}
export OPENSEARCH_PASSWORD_PARAM=/ltr-demo/opensearch-password
EOF
source .ltr.env
mkdir -p policies
```

## Create the S3 bucket

```bash
if [ "$AWS_REGION" = us-east-1 ]; then
  aws s3api create-bucket --bucket "$LTR_BUCKET"
else
  aws s3api create-bucket --bucket "$LTR_BUCKET" --create-bucket-configuration "LocationConstraint=$AWS_REGION"
fi
aws s3api put-public-access-block --bucket "$LTR_BUCKET" \
  --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
aws s3api put-bucket-encryption --bucket "$LTR_BUCKET" \
  --server-side-encryption-configuration '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'
```

The example config below writes these keys.

| Key | Written by |
|---|---|
| `ltr/data/ltr_dataset.csv.gz` | `ltr:aggregate` |
| `ltr/data/ltr_dataset.serving.json` | `ltr:aggregate` |
| `ltr/models/<model>-<unix time>/model.tar.gz` | `ltr:train` when it deploys |

## Create the SageMaker execution role

The endpoint uses this role to read the model package, pull the image and write logs. The lookup uses the gem installed in the local guide. For a custom `deploy.image_uri`, export `LTR_IMAGE_ACCOUNT` as its registry account before the block. Change the ECR repository in the policy to match.

```bash
export LTR_IMAGE_ACCOUNT="${LTR_IMAGE_ACCOUNT:-$(bundle exec ruby -e 'require "ltr"; puts Ltr::Deploy::SagemakerEndpoint::IMAGE_REGISTRY_ACCOUNTS.fetch(ENV.fetch("AWS_REGION"))')}"
cat > policies/sagemaker-trust.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    { "Effect": "Allow", "Principal": { "Service": "sagemaker.amazonaws.com" }, "Action": "sts:AssumeRole" }
  ]
}
EOF
cat > policies/sagemaker-execution.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    { "Effect": "Allow", "Action": "s3:GetObject", "Resource": "arn:aws:s3:::$LTR_BUCKET/ltr/models/*" },
    { "Effect": "Allow", "Action": "ecr:GetAuthorizationToken", "Resource": "*" },
    { "Effect": "Allow", "Action": ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"], "Resource": "arn:aws:ecr:$AWS_REGION:$LTR_IMAGE_ACCOUNT:repository/sagemaker-xgboost" },
    { "Effect": "Allow", "Action": ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"], "Resource": "arn:aws:logs:$AWS_REGION:$AWS_ACCOUNT_ID:log-group:/aws/sagemaker/*" }
  ]
}
EOF
aws iam create-role --role-name "$LTR_ROLE_NAME" --assume-role-policy-document file://policies/sagemaker-trust.json
aws iam put-role-policy --role-name "$LTR_ROLE_NAME" --policy-name ltr-demo-execution --policy-document file://policies/sagemaker-execution.json
```

## Give the runner its permissions

The runner is the user or role that runs the rake tasks and calls the endpoint. Create this policy and attach it to that identity. For an SSO role, attach it through the permission set.

```bash
cat > policies/runner.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    { "Effect": "Allow", "Action": ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"], "Resource": "arn:aws:s3:::$LTR_BUCKET/ltr/*" },
    { "Effect": "Allow", "Action": "s3:ListBucket", "Resource": "arn:aws:s3:::$LTR_BUCKET" },
    {
      "Effect": "Allow",
      "Action": ["ssm:GetParameter", "ssm:PutParameter"],
      "Resource": [
        "arn:aws:ssm:$AWS_REGION:$AWS_ACCOUNT_ID:parameter/ltr/$LTR_MODEL_NAME/*",
        "arn:aws:ssm:$AWS_REGION:$AWS_ACCOUNT_ID:parameter$OPENSEARCH_PASSWORD_PARAM"
      ]
    },
    {
      "Effect": "Allow",
      "Action": ["sagemaker:CreateModel", "sagemaker:CreateEndpointConfig", "sagemaker:CreateEndpoint", "sagemaker:UpdateEndpoint", "sagemaker:DescribeEndpoint", "sagemaker:InvokeEndpoint"],
      "Resource": [
        "arn:aws:sagemaker:$AWS_REGION:$AWS_ACCOUNT_ID:model/$LTR_MODEL_NAME*",
        "arn:aws:sagemaker:$AWS_REGION:$AWS_ACCOUNT_ID:endpoint-config/$LTR_MODEL_NAME*",
        "arn:aws:sagemaker:$AWS_REGION:$AWS_ACCOUNT_ID:endpoint/$LTR_MODEL_NAME*"
      ]
    },
    { "Effect": "Allow", "Action": "iam:PassRole", "Resource": "$LTR_ROLE_ARN", "Condition": { "StringEquals": { "iam:PassedToService": "sagemaker.amazonaws.com" } } }
  ]
}
EOF
aws iam create-policy --policy-name ltr-demo-runner --policy-document file://policies/runner.json
```

## Connect to OpenSearch

Use a cluster that accepts basic auth and has `ubi_queries` and `ubi_events` indices matching [UBI documents](ubi-documents.md#required-field-types). The gem does not sign requests with IAM. Set the URL, then store and load the password.

```bash
export OPENSEARCH_URL=https://your-cluster.example.com:9200
echo "export OPENSEARCH_URL=$OPENSEARCH_URL" >> .ltr.env
read -r -s -p "OpenSearch password: " PW && echo
aws ssm put-parameter --name "$OPENSEARCH_PASSWORD_PARAM" --type SecureString --value "$PW" --overwrite
unset PW
OPENSEARCH_PASSWORD="$(aws ssm get-parameter --name "$OPENSEARCH_PASSWORD_PARAM" --with-decryption --query Parameter.Value --output text)"
export OPENSEARCH_PASSWORD
```

Load the password again in each new terminal after sourcing `.ltr.env`.

## Install the gem on the runner

Add `aws-sdk-s3`, `aws-sdk-ssm`, `aws-sdk-sagemaker` and `aws-sdk-sagemakerruntime` to the `Gemfile` from the local guide. Run `bundle install`.

## Write the config

Copy `config/ltr/local.yml` to `config/ltr/aws.yml`. Edit the copy to add or replace the keys below in their existing sections. Keep the other settings from the local guide and adjust them for your UBI data. See the [config reference](config.md) for the other keys.

```yaml
model:
  name: <%= ENV.fetch("LTR_MODEL_NAME") %>

training:
  modelling_dataset_path: s3://<%= ENV.fetch("LTR_BUCKET") %>/ltr/data/ltr_dataset.csv
  s3_region: <%= ENV.fetch("AWS_REGION") %>

ubi_data_loader:
  opensearch:
    url: <%= ENV.fetch("OPENSEARCH_URL").to_json %>
    username: <%= ENV.fetch("OPENSEARCH_USERNAME").to_json %>
    password: <%= ENV.fetch("OPENSEARCH_PASSWORD").to_json %>

deploy:
  enabled: true
  local: false
  sagemaker_bucket: <%= ENV.fetch("LTR_BUCKET") %>
  execution_role: <%= ENV.fetch("LTR_ROLE_ARN") %>

ssm:
  enabled: true
  all_features_param_path: /ltr/<%= ENV.fetch("LTR_MODEL_NAME") %>/all_features
  feature_store_features_param_path: /ltr/<%= ENV.fetch("LTR_MODEL_NAME") %>/feature_store_features
  hyperparameters_param_path: /ltr/<%= ENV.fetch("LTR_MODEL_NAME") %>/hyperparameters
```

The example config sets `deploy.instance_type` to `ml.m5.large` and `deploy.instance_count` to `1`. The S3, SSM and SageMaker Runtime clients use the AWS SDK region. The deployer uses `training.s3_region`. This guide sets both to `AWS_REGION`.

## Run the pipelines

Run these commands in order. `ltr:optimize` writes its chosen values to SSM and updates `config/ltr/aws.yml`.

### Aggregate

```bash
bundle exec rake "ltr:aggregate[config/ltr/base.yml,config/ltr/aws.yml]"
aws s3 ls "s3://$LTR_BUCKET/ltr/data/"
```

### Optimize

```bash
bundle exec rake "ltr:optimize[config/ltr/base.yml,config/ltr/aws.yml]"
```

### Train and deploy

```bash
bundle exec rake "ltr:train[config/ltr/base.yml,config/ltr/aws.yml]"
aws sagemaker describe-endpoint --endpoint-name "$LTR_ENDPOINT" --query EndpointStatus --output text
```

The task deploys only when its metric passes the [deploy gate](config.md#deploy). It waits for the endpoint to reach `InService` on the new config.

The model package contains these files.

```text
model.tar.gz
├── xgboost-model.ubj
└── code/
    ├── inference.py
    ├── requirements.txt
    ├── features.json
    └── feature_store.json  (when a feature store is built)
```

## Call the endpoint

Send search-time features for the candidates to rerank. This example uses the feature names from the local guide. Use document IDs and feature names from your own data.

```bash
cat > payload.json <<'EOF'
{
  "items": [
    { "id": "doc1", "fields": [{ "name": "relevancy", "value": 9.2 }, { "name": "bm25_name", "value": 8.1 }, { "name": "bm25_description", "value": 4.0 }] },
    { "id": "doc2", "fields": [{ "name": "relevancy", "value": 8.7 }, { "name": "bm25_name", "value": 7.9 }, { "name": "bm25_description", "value": 3.2 }] }
  ]
}
EOF
aws sagemaker-runtime invoke-endpoint --endpoint-name "$LTR_ENDPOINT" --content-type application/json \
  --cli-binary-format raw-in-base64-out --body file://payload.json out.json
cat out.json
```

See [Inference](inference.md#inference-response) for the response shape and [Errors](errors.md) for failures.
