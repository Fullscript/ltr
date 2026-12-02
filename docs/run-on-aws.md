# Run the pipelines on AWS

This guide runs the same three pipelines as the [local guide](run-locally.md). The backing services change. The dataset goes to S3. The chosen features go to SSM. The model is served from a SageMaker endpoint. Your app calls that endpoint.

Do the local guide first. This guide continues in the same `ltr-demo` project and reuses its `Gemfile`, `Rakefile`, `config/ltr/base.yml`, mapping files and `scripts/seed_ubi.rb`.

Every `Expect:` block in this guide is example output. It comes from an offline check with stubbed AWS responses, not from a real AWS account. The metric and hyperparameter numbers will differ from run to run.

```mermaid
flowchart LR
  A[OpenSearch with UBI data] --> B[ltr:aggregate]
  B --> C[S3 dataset]
  C --> D[ltr:optimize]
  D --> E[SSM parameters]
  E --> F[ltr:train]
  F --> G[S3 model.tar.gz]
  G --> H[SageMaker endpoint]
  I[Your app] -->|InvokeEndpoint| H
```

## What it costs

The endpoint is billed every hour it exists, even with no traffic. The default instance is `ml.m5.large`. An OpenSearch domain is billed by the hour too, if you create one in the OpenSearch section. Check the current prices on the [SageMaker pricing page](https://aws.amazon.com/sagemaker/ai/pricing/) and the [OpenSearch Service pricing page](https://aws.amazon.com/opensearch-service/pricing/) before you start. Run the teardown step when you finish.

## Before you start

- The local guide is done.
- AWS CLI v2 is installed and signed in. Check it with `aws sts get-caller-identity`.
- Your region is in `Ltr::Deploy::SagemakerEndpoint::IMAGE_REGISTRY_ACCOUNTS`, the regions where the deployer has a built-in `sagemaker-xgboost` image. In any other region, set `deploy.image_uri` in your config to a `sagemaker-xgboost` ECR image in that region.
- The endpoint can reach PyPI when it starts. The container runs `pip install` for `code/requirements.txt`, so an endpoint that cannot reach PyPI fails to start.
- You can create IAM roles and policies, S3 buckets, SSM parameters and SageMaker resources.
- The machine that runs the pipelines can reach your OpenSearch cluster.
- `tar` is installed.
- `jq` is installed.

## Set your variables

Run this block once. Every later block uses only these variables. The block saves them to `.ltr.env`. In a new terminal, run `source .ltr.env`.

Change `AWS_REGION` if you want another supported region. If you use your own OpenSearch cluster, set `OPENSEARCH_USERNAME` before you run the block. You set `OPENSEARCH_URL` in [path A](#path-a-you-already-have-a-cluster-with-ubi-data).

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
export LTR_INSTANCE_TYPE=ml.m5.large
export LTR_RUNNER_POLICY=ltr-demo-runner
export LTR_APP_POLICY=ltr-demo-app
export LTR_RUNNER_USER=${LTR_RUNNER_USER:-}
export LTR_RUNNER_ROLE=${LTR_RUNNER_ROLE:-}
export LTR_APP_ROLE=${LTR_APP_ROLE:-}
export LTR_OS_DOMAIN=ltr-demo
export OPENSEARCH_USERNAME=${OPENSEARCH_USERNAME:-ltr_admin}
export OPENSEARCH_PASSWORD_PARAM=/ltr-demo/opensearch-password
EOF
source .ltr.env
mkdir -p policies
echo "$LTR_BUCKET"
```

`LTR_RUNNER_USER`, `LTR_RUNNER_ROLE` and `LTR_APP_ROLE` are optional. The permissions section attaches policies to them when they are set.

Expect:

```text
ltr-demo-123456789012-us-east-1
```

The gem reads its S3, SSM and SageMaker Runtime region from the AWS SDK default. The deployer reads its region from `training.s3_region`. Both come from `AWS_REGION` here, so they always match.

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
aws s3api get-public-access-block --bucket "$LTR_BUCKET" --query 'PublicAccessBlockConfiguration.BlockPublicAcls'
```

Expect:

```text
true
```

What the gem writes:

| Key | Written by |
|---|---|
| `ltr/data/ltr_dataset.csv.gz` | `ltr:aggregate` |
| `ltr/models/<model>-<unix time>/model.tar.gz` | `ltr:train`, one per deploy |

The feature store is not written to S3 by the pipelines. `ltr:train` packs it inside `model.tar.gz`.

## Create the SageMaker execution role

The endpoint runs as this role. It reads the model from S3, pulls the inference image from the AWS ECR account that owns the image, and writes logs.

The policy below allows ECR pulls from the `sagemaker-xgboost` repository in the registry account of your region. Set `LTR_IMAGE_ACCOUNT` to the registry account first, because the account differs by region. The table shows what to set in each case.

| Case | What to do |
|---|---|
| Your region is in `IMAGE_REGISTRY_ACCOUNTS` | Run the lookup below. It saves `LTR_IMAGE_ACCOUNT` to `.ltr.env`. |
| Your region is not in `IMAGE_REGISTRY_ACCOUNTS` | The lookup fails and saves nothing. Set `LTR_IMAGE_ACCOUNT` to the 12-digit account at the start of your `deploy.image_uri` and add the `export` line to `.ltr.env` yourself. |
| `deploy.image_uri` is in another account or repository | Change the ECR `Resource` to match. |

```bash
export LTR_IMAGE_ACCOUNT="$(bundle exec ruby -e 'require "ltr"; puts Ltr::Deploy::SagemakerEndpoint::IMAGE_REGISTRY_ACCOUNTS.fetch(ENV.fetch("AWS_REGION"))')"
test -n "$LTR_IMAGE_ACCOUNT" && echo "export LTR_IMAGE_ACCOUNT=$LTR_IMAGE_ACCOUNT" >> .ltr.env
echo "$LTR_IMAGE_ACCOUNT"
```

Expect the account for your region. In `us-east-1` it is `683313688378`.

```bash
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
    {
      "Effect": "Allow",
      "Action": ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability"],
      "Resource": "arn:aws:ecr:$AWS_REGION:$LTR_IMAGE_ACCOUNT:repository/sagemaker-xgboost"
    },
    {
      "Effect": "Allow",
      "Action": ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"],
      "Resource": "arn:aws:logs:$AWS_REGION:$AWS_ACCOUNT_ID:log-group:/aws/sagemaker/*"
    },
    { "Effect": "Allow", "Action": "cloudwatch:PutMetricData", "Resource": "*" }
  ]
}
EOF
jq empty policies/sagemaker-trust.json policies/sagemaker-execution.json
aws iam create-role --role-name "$LTR_ROLE_NAME" --assume-role-policy-document file://policies/sagemaker-trust.json
aws iam put-role-policy --role-name "$LTR_ROLE_NAME" --policy-name ltr-demo-execution --policy-document file://policies/sagemaker-execution.json
aws iam get-role --role-name "$LTR_ROLE_NAME" --query Role.Arn --output text
```

Expect:

```text
arn:aws:iam::123456789012:role/ltr-demo-sagemaker-execution
```

## Give the runner its permissions

The runner is the user or role that runs the rake tasks. The app only calls the endpoint. Each gets its own policy.

```bash
cat > policies/runner.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    { "Effect": "Allow", "Action": ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"], "Resource": "arn:aws:s3:::$LTR_BUCKET/ltr/*" },
    { "Effect": "Allow", "Action": "s3:ListBucket", "Resource": "arn:aws:s3:::$LTR_BUCKET" },
    {
      "Effect": "Allow",
      "Action": ["ssm:GetParameter", "ssm:PutParameter", "ssm:GetParametersByPath"],
      "Resource": [
        "arn:aws:ssm:$AWS_REGION:$AWS_ACCOUNT_ID:parameter/ltr/$LTR_MODEL_NAME",
        "arn:aws:ssm:$AWS_REGION:$AWS_ACCOUNT_ID:parameter/ltr/$LTR_MODEL_NAME/*",
        "arn:aws:ssm:$AWS_REGION:$AWS_ACCOUNT_ID:parameter$OPENSEARCH_PASSWORD_PARAM"
      ]
    },
    {
      "Effect": "Allow",
      "Action": [
        "sagemaker:CreateModel", "sagemaker:DescribeModel", "sagemaker:DeleteModel",
        "sagemaker:CreateEndpointConfig", "sagemaker:DescribeEndpointConfig", "sagemaker:DeleteEndpointConfig",
        "sagemaker:CreateEndpoint", "sagemaker:UpdateEndpoint", "sagemaker:DescribeEndpoint", "sagemaker:DeleteEndpoint"
      ],
      "Resource": [
        "arn:aws:sagemaker:$AWS_REGION:$AWS_ACCOUNT_ID:model/$LTR_MODEL_NAME*",
        "arn:aws:sagemaker:$AWS_REGION:$AWS_ACCOUNT_ID:endpoint-config/$LTR_MODEL_NAME*",
        "arn:aws:sagemaker:$AWS_REGION:$AWS_ACCOUNT_ID:endpoint/$LTR_MODEL_NAME*"
      ]
    },
    { "Effect": "Allow", "Action": ["sagemaker:ListModels", "sagemaker:ListEndpointConfigs", "sagemaker:ListEndpoints"], "Resource": "*" },
    {
      "Effect": "Allow",
      "Action": "iam:PassRole",
      "Resource": "$LTR_ROLE_ARN",
      "Condition": { "StringEquals": { "iam:PassedToService": "sagemaker.amazonaws.com" } }
    },
    { "Effect": "Allow", "Action": "cloudwatch:GetMetricStatistics", "Resource": "*" },
    { "Effect": "Allow", "Action": ["logs:FilterLogEvents", "logs:GetLogEvents"], "Resource": "arn:aws:logs:$AWS_REGION:$AWS_ACCOUNT_ID:log-group:/aws/sagemaker/Endpoints/$LTR_ENDPOINT:*" }
  ]
}
EOF
cat > policies/app.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    { "Effect": "Allow", "Action": "sagemaker:InvokeEndpoint", "Resource": "arn:aws:sagemaker:$AWS_REGION:$AWS_ACCOUNT_ID:endpoint/$LTR_ENDPOINT" }
  ]
}
EOF
jq empty policies/runner.json policies/app.json
RUNNER_POLICY_ARN="$(aws iam create-policy --policy-name "$LTR_RUNNER_POLICY" --policy-document file://policies/runner.json --query Policy.Arn --output text)"
APP_POLICY_ARN="$(aws iam create-policy --policy-name "$LTR_APP_POLICY" --policy-document file://policies/app.json --query Policy.Arn --output text)"
echo "export RUNNER_POLICY_ARN=$RUNNER_POLICY_ARN" >> .ltr.env
echo "export APP_POLICY_ARN=$APP_POLICY_ARN" >> .ltr.env
echo "$RUNNER_POLICY_ARN"
```

Expect:

```text
arn:aws:iam::123456789012:policy/ltr-demo-runner
```

Attach the policies to whoever needs them. If you run the pipelines as the admin that made these resources, you can skip this block. For an SSO role, attach the policy through your permission set instead.

```bash
if [ -n "$LTR_RUNNER_USER" ]; then aws iam attach-user-policy --user-name "$LTR_RUNNER_USER" --policy-arn "$RUNNER_POLICY_ARN"; fi
if [ -n "$LTR_RUNNER_ROLE" ]; then aws iam attach-role-policy --role-name "$LTR_RUNNER_ROLE" --policy-arn "$RUNNER_POLICY_ARN"; fi
if [ -n "$LTR_APP_ROLE" ]; then aws iam attach-role-policy --role-name "$LTR_APP_ROLE" --policy-arn "$APP_POLICY_ARN"; fi
```

## Connect to OpenSearch

The gem connects with a username and password, or with no auth. It does not sign requests with IAM (SigV4). So these do not work:

- A domain that allows only IAM access.
- OpenSearch Serverless.

Use fine-grained access control with an internal user.

### Path A: you already have a cluster with UBI data

The cluster must accept basic auth and be reachable from the runner. Its `ubi_queries` and `ubi_events` indices must match [UBI documents](ubi-documents.md#required-field-types). Set the cluster URL and store the password in SSM, then check the data:

```bash
export OPENSEARCH_URL=https://your-cluster.example.com:9200
echo "export OPENSEARCH_URL=$OPENSEARCH_URL" >> .ltr.env
read -r -s -p "OpenSearch password: " PW && echo
aws ssm put-parameter --name "$OPENSEARCH_PASSWORD_PARAM" --type SecureString --value "$PW" --overwrite
unset PW
OPENSEARCH_PASSWORD="$(aws ssm get-parameter --name "$OPENSEARCH_PASSWORD_PARAM" --with-decryption --query Parameter.Value --output text)"
export OPENSEARCH_PASSWORD
curl -s -u "$OPENSEARCH_USERNAME:$OPENSEARCH_PASSWORD" "$OPENSEARCH_URL/ubi_events/_count?filter_path=count"
```

Then go to the next section.

### Path B: create a small domain to try it out

This makes a one-node domain with HTTPS only, encryption at rest and node-to-node encryption. Its endpoint is public and protected by the master user's password and your IP address. Delete it when you finish.

```bash
OPENSEARCH_PASSWORD="Aa1!$(openssl rand -hex 12)"
aws ssm put-parameter --name "$OPENSEARCH_PASSWORD_PARAM" --type SecureString --value "$OPENSEARCH_PASSWORD" --overwrite
MY_IP="$(curl -s https://checkip.amazonaws.com)"
cat > policies/opensearch-access.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": { "AWS": "*" },
      "Action": "es:ESHttp*",
      "Resource": "arn:aws:es:$AWS_REGION:$AWS_ACCOUNT_ID:domain/$LTR_OS_DOMAIN/*",
      "Condition": { "IpAddress": { "aws:SourceIp": "$MY_IP" } }
    }
  ]
}
EOF
jq empty policies/opensearch-access.json
aws opensearch create-domain --domain-name "$LTR_OS_DOMAIN" --engine-version OpenSearch_2.19 \
  --cluster-config InstanceType=t3.small.search,InstanceCount=1 \
  --ebs-options EBSEnabled=true,VolumeType=gp3,VolumeSize=10 \
  --node-to-node-encryption-options Enabled=true \
  --encryption-at-rest-options Enabled=true \
  --domain-endpoint-options EnforceHTTPS=true,TLSSecurityPolicy=Policy-Min-TLS-1-2-2019-07 \
  --advanced-security-options "Enabled=true,InternalUserDatabaseEnabled=true,MasterUserOptions={MasterUserName=$OPENSEARCH_USERNAME,MasterUserPassword=$OPENSEARCH_PASSWORD}" \
  --access-policies file://policies/opensearch-access.json
until [ "$(aws opensearch describe-domain --domain-name "$LTR_OS_DOMAIN" --query DomainStatus.Processing --output text)" = False ]; do sleep 30; done
OPENSEARCH_URL="https://$(aws opensearch describe-domain --domain-name "$LTR_OS_DOMAIN" --query DomainStatus.Endpoint --output text)"
echo "export OPENSEARCH_URL=$OPENSEARCH_URL" >> .ltr.env
export OPENSEARCH_URL OPENSEARCH_PASSWORD
curl -s -u "$OPENSEARCH_USERNAME:$OPENSEARCH_PASSWORD" "$OPENSEARCH_URL/_cluster/health?filter_path=status"
```

A new domain takes 15 to 30 minutes. Expect `{"status":"green"}`.

Create the indices and load the fake data with the files from the [local guide](run-locally.md):

```bash
curl -s -u "$OPENSEARCH_USERNAME:$OPENSEARCH_PASSWORD" -X PUT "$OPENSEARCH_URL/ubi_queries" -H 'Content-Type: application/json' -d @config/ltr/ubi_queries.mapping.json
echo
curl -s -u "$OPENSEARCH_USERNAME:$OPENSEARCH_PASSWORD" -X PUT "$OPENSEARCH_URL/ubi_events" -H 'Content-Type: application/json' -d @config/ltr/ubi_events.mapping.json
echo
bundle exec ruby scripts/seed_ubi.rb
```

The seed script reads `OPENSEARCH_URL`, `OPENSEARCH_USERNAME` and `OPENSEARCH_PASSWORD`. Expect `queries: 3000` and `events: 42614`.

## Install the gem on the runner

Use the same `Gemfile`, `Rakefile` and `bundle install` as the local guide. First add `aws-sdk-s3`, `aws-sdk-ssm`, `aws-sdk-sagemaker` and `aws-sdk-sagemakerruntime` to the `Gemfile`, then run `bundle install` again. A laptop is fine for the first run. [Retrain on a schedule](#retrain-on-a-schedule) covers the rest.

## Write the config

Use the same `config/ltr/base.yml` copy as the local guide. Then write `config/ltr/aws.yml`. Every account value comes from the variables. Every key is listed in the [Config reference](config.md). The file holds only the keys that differ from `base.yml`, plus the three sections that `ltr:optimize` rewrites.

```bash
cat > config/ltr/aws.yml <<'EOF'
model:
  name: <%= ENV.fetch("LTR_MODEL_NAME") %>
  hyperparameters:
    n_estimators: 100

training:
  modelling_dataset_path: s3://<%= ENV.fetch("LTR_BUCKET") %>/ltr/data/ltr_dataset.csv
  s3_region: <%= ENV.fetch("AWS_REGION") %>

search_time_features:
  - relevancy
  - bm25_name
  - bm25_description

feature_store:
  features:
    - view_count
    - add_to_cart_count
    - purchase_count

ubi_data_loader:
  n_events: 50000
  opensearch:
    url: <%= ENV.fetch("OPENSEARCH_URL") %>
    username: <%= ENV.fetch("OPENSEARCH_USERNAME") %>
    password: <%= ENV.fetch("OPENSEARCH_PASSWORD") %>

optimization:
  iterations: 10
  search_time_features:
    - relevancy
    - bm25_name
    - bm25_description
  feature_store_features:
    - view_count
    - add_to_cart_count
    - purchase_count
    - cart_conversion
    - purchase_conversion

deploy:
  enabled: true
  sagemaker_bucket: <%= ENV.fetch("LTR_BUCKET") %>
  execution_role: <%= ENV.fetch("LTR_ROLE_ARN") %>
  instance_type: <%= ENV.fetch("LTR_INSTANCE_TYPE") %>
  metric: ndcg@12

ssm:
  enabled: true
  all_features_param_path: /ltr/<%= ENV.fetch("LTR_MODEL_NAME") %>/all_features
  feature_store_features_param_path: /ltr/<%= ENV.fetch("LTR_MODEL_NAME") %>/feature_store_features
  hyperparameters_param_path: /ltr/<%= ENV.fetch("LTR_MODEL_NAME") %>/hyperparameters
EOF
```

The copied `base.yml` reads the role and bucket from env vars. This override sets both, so always keep `execution_role` and `sagemaker_bucket` in it.

`AWS_REGION` must equal `training.s3_region`. The file reads both from the same variable.

The override holds `model.hyperparameters`, `search_time_features` and `feature_store.features` for the same reason as the local guide. `ltr:optimize` rewrites those sections. It also adds an `optimized_features` list at the end of the override file.

Load the OpenSearch password before every run:

```bash
source .ltr.env
OPENSEARCH_PASSWORD="$(aws ssm get-parameter --name "$OPENSEARCH_PASSWORD_PARAM" --with-decryption --query Parameter.Value --output text)"
export OPENSEARCH_PASSWORD
```

## Run the pipelines

Run them in this order. Each step ends with a check.

First check that `OPENSEARCH_URL` points at your cluster. The check fails when it is empty or contains `localhost`.

```bash
case "${OPENSEARCH_URL:-}" in ""|*localhost*) echo "OPENSEARCH_URL is empty or points at localhost: $OPENSEARCH_URL" >&2; false ;; esac
```

It prints nothing when the URL is fine.

### Aggregate

```bash
bundle exec rake "ltr:aggregate[config/ltr/base.yml,config/ltr/aws.yml]" 2>&1 | grep "ltr:aggregate" | sed 's/.*INFO -- : //'
aws s3 ls "s3://$LTR_BUCKET/ltr/data/"
```

Expect:

```text
ltr:aggregate base config: config/ltr/base.yml, override config: config/ltr/aws.yml
ltr:aggregate wrote 1182 rows to s3://ltr-demo-123456789012-us-east-1/ltr/data/ltr_dataset.csv
2026-11-16 10:19:12      66315 ltr_dataset.csv.gz
```

### Optimize

```bash
bundle exec rake "ltr:optimize[config/ltr/base.yml,config/ltr/aws.yml]" 2>&1 | grep "ltr:optimize" | sed 's/.*INFO -- : //'
aws ssm get-parameters-by-path --path "/ltr/$LTR_MODEL_NAME/" --query 'Parameters[].Name' --output text
```

Expect:

```text
ltr:optimize base config: config/ltr/base.yml, override config: config/ltr/aws.yml
ltr:optimize search_time_features: ["relevancy", "relevancy_relative_score"]
ltr:optimize feature_store_features: ["view_count", "purchase_count"]
ltr:optimize hyperparameters: {:eval_metric=>"ndcg@12", ..., ...}
/ltr/ltr-demo/all_features	/ltr/ltr-demo/feature_store_features	/ltr/ltr-demo/hyperparameters
```

`ltr:train` fails with `Aws::SSM::Errors::ParameterNotFound` until this step has written to SSM.

### Train and deploy

```bash
bundle exec rake "ltr:train[config/ltr/base.yml,config/ltr/aws.yml]" 2>&1 | grep "ltr:train" | sed 's/.*INFO -- : //'
```

Expect:

```text
ltr:train base config: config/ltr/base.yml, override config: config/ltr/aws.yml
ltr:train metrics: {"map@10"=>..., "mrr@10"=>..., "ndcg"=>..., "ndcg@5"=>..., "ndcg@12"=>..., "precision"=>..., "precision@5"=>..., "recall@5"=>...}
ltr:train sagemaker deploy: deployed=true, reason=threshold_met
ltr:train local deploy: deployed=false, reason=not_configured
```

The task trains the model, then deploys it when the metric passes the gate. The deploy builds `model.tar.gz`, uploads it to S3, and creates a SageMaker model and endpoint config. Then it creates the endpoint `$LTR_ENDPOINT`, or updates it in place if it exists. The task waits until the endpoint is `InService`. It keeps polling on the `Creating`, `Updating`, `SystemUpdating` and `RollingBack` statuses. It stops at once on `Failed`. It also stops when the endpoint is `InService` but serves an older endpoint config than the one just deployed, which means the update rolled back and the old model is still serving. A new endpoint often takes 5 to 15 minutes. The wait stops after about an hour.

Check the endpoint:

```bash
aws sagemaker describe-endpoint --endpoint-name "$LTR_ENDPOINT" --query EndpointStatus --output text
```

Expect:

```text
InService
```

### The deploy gate

The task deploys only when `deploy.metric` is at least `deploy.minimum_metric_value`. When it is not, the task still passes and prints:

```text
ltr:train sagemaker deploy: deployed=false, reason=below_threshold, metric=ndcg@12, score=0.996, threshold=0.999
```

Lower `minimum_metric_value` in `config/ltr/aws.yml` to deploy anyway. Read the metric names in the `ltr:train metrics` line.

With `deploy.local: true`, the local save uses the same minimum. Below it, the task writes no file.

## Call the endpoint

Send the search-time features only. The endpoint adds the stored features from the feature store inside `model.tar.gz`.

```bash
cat > payload.json <<'EOF'
{
  "items": [
    { "id": "p01-23", "fields": [{ "name": "relevancy", "value": 9.2 }, { "name": "bm25_name", "value": 8.1 }, { "name": "bm25_description", "value": 4.0 }] },
    { "id": "p01-15", "fields": [{ "name": "relevancy", "value": 8.7 }, { "name": "bm25_name", "value": 7.9 }, { "name": "bm25_description", "value": 3.2 }] },
    { "id": "p01-02", "fields": [{ "name": "relevancy", "value": 6.1 }, { "name": "bm25_name", "value": 5.0 }, { "name": "bm25_description", "value": 2.2 }] }
  ]
}
EOF
aws sagemaker-runtime invoke-endpoint --endpoint-name "$LTR_ENDPOINT" --content-type application/json \
  --cli-binary-format raw-in-base64-out --body file://payload.json out.json
cat out.json
```

Expect:

```text
{"items": [{"item": "p01-23", "score": 2.6748435497283936}, {"item": "p01-15", "score": 2.4464991092681885}, {"item": "p01-02", "score": -1.3254777193069458}], "took_seconds": 0.005}
```

The same call from Ruby:

```bash
bundle exec ruby -e 'require "ltr"; payload = JSON.parse(File.read("payload.json")); puts Ltr::Inference::SagemakerClient.call(payload, nil, ENV.fetch("LTR_ENDPOINT")).to_json'
```

The response shape is in [Inference](inference.md#inference-response). A product id that is not in the feature store gets missing stored features. XGBoost treats them as missing.

## Use it in your app

[Inference](inference.md) shows how to call the endpoint from your app, how to set the timeouts, and how to fall back to the original order when the call fails. See its [Failures](inference.md#failures) section.

## Retrain on a schedule

Run `ltr:aggregate` then `ltr:train` often, for example every night. Run `ltr:optimize` less often, for example every week. These cadences are examples.

```bash
mkdir -p bin
cat > bin/ltr-run <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source .ltr.env
OPENSEARCH_PASSWORD="$(aws ssm get-parameter --name "$OPENSEARCH_PASSWORD_PARAM" --with-decryption --query Parameter.Value --output text)"
export OPENSEARCH_PASSWORD
for task in "$@"; do
  bundle exec rake "ltr:${task}[config/ltr/base.yml,config/ltr/aws.yml]"
done
EOF
chmod +x bin/ltr-run
```

A cron example:

```text
0 3 * * *  /srv/ltr-demo/bin/ltr-run aggregate train
0 2 * * 0  /srv/ltr-demo/bin/ltr-run aggregate optimize train
```

For a large pull, set `dataset_builder.aggregation_engine: sqlite` and `dataset_aggregation.staging_root` to a disk with room. The `ruby` engine holds every event in memory. The `sqlite` engine needs `gem "sqlite3", "~> 2.0"` in your `Gemfile`.

Each run updates the same endpoint in place.

## Monitor and roll back

CloudWatch has `Invocations`, `ModelLatency` and `5XXError` under the `AWS/SageMaker` namespace. Read the endpoint logs with:

```bash
aws logs tail "/aws/sagemaker/Endpoints/$LTR_ENDPOINT" --since 1h
```

List the endpoint configs, newest first:

```bash
aws sagemaker list-endpoint-configs --name-contains "$LTR_MODEL_NAME" --sort-by CreationTime --sort-order Descending \
  --query 'EndpointConfigs[].EndpointConfigName' --output text
```

Roll back to the previous config:

```bash
PREVIOUS="$(aws sagemaker list-endpoint-configs --name-contains "$LTR_MODEL_NAME" --sort-by CreationTime --sort-order Descending \
  --query 'EndpointConfigs[1].EndpointConfigName' --output text)"
aws sagemaker update-endpoint --endpoint-name "$LTR_ENDPOINT" --endpoint-config-name "$PREVIOUS"
```

Every train run adds one model and one endpoint config. Delete the old ones. This keeps the newest three:

```bash
for config in $(aws sagemaker list-endpoint-configs --name-contains "$LTR_MODEL_NAME" --sort-by CreationTime --sort-order Descending \
  --query 'EndpointConfigs[3:].EndpointConfigName' --output text); do
  aws sagemaker delete-endpoint-config --endpoint-config-name "$config"
  aws sagemaker delete-model --model-name "${config%-config}"
done
```

## Tear it all down

Run this with the admin identity that created the resources. It deletes the endpoint first, then everything it used.

```bash
aws sagemaker delete-endpoint --endpoint-name "$LTR_ENDPOINT"
for config in $(aws sagemaker list-endpoint-configs --name-contains "$LTR_MODEL_NAME" --query 'EndpointConfigs[].EndpointConfigName' --output text); do
  aws sagemaker delete-endpoint-config --endpoint-config-name "$config"
done
for model in $(aws sagemaker list-models --name-contains "$LTR_MODEL_NAME" --query 'Models[].ModelName' --output text); do
  aws sagemaker delete-model --model-name "$model"
done
aws s3 rm "s3://$LTR_BUCKET" --recursive
aws s3api delete-bucket --bucket "$LTR_BUCKET"
for name in $(aws ssm get-parameters-by-path --path "/ltr/$LTR_MODEL_NAME/" --query 'Parameters[].Name' --output text); do
  aws ssm delete-parameter --name "$name"
done
aws ssm delete-parameter --name "$OPENSEARCH_PASSWORD_PARAM"
if [ -n "$LTR_RUNNER_USER" ]; then aws iam detach-user-policy --user-name "$LTR_RUNNER_USER" --policy-arn "$RUNNER_POLICY_ARN"; fi
if [ -n "$LTR_RUNNER_ROLE" ]; then aws iam detach-role-policy --role-name "$LTR_RUNNER_ROLE" --policy-arn "$RUNNER_POLICY_ARN"; fi
if [ -n "$LTR_APP_ROLE" ]; then aws iam detach-role-policy --role-name "$LTR_APP_ROLE" --policy-arn "$APP_POLICY_ARN"; fi
aws iam delete-policy --policy-arn "$RUNNER_POLICY_ARN"
aws iam delete-policy --policy-arn "$APP_POLICY_ARN"
aws iam delete-role-policy --role-name "$LTR_ROLE_NAME" --policy-name ltr-demo-execution
aws iam delete-role --role-name "$LTR_ROLE_NAME"
```

If you made the domain in path B, delete it too:

```bash
aws opensearch delete-domain --domain-name "$LTR_OS_DOMAIN"
```

Check that nothing is left. Each command should print nothing or an empty list:

```bash
aws sagemaker list-endpoints --name-contains "$LTR_MODEL_NAME" --query 'Endpoints[].EndpointName' --output text
aws sagemaker list-models --name-contains "$LTR_MODEL_NAME" --query 'Models[].ModelName' --output text
aws s3 ls | grep "$LTR_BUCKET" || echo "no bucket"
aws ssm get-parameters-by-path --path "/ltr/$LTR_MODEL_NAME/" --query 'Parameters[].Name' --output text
aws iam list-roles --query "Roles[?RoleName=='$LTR_ROLE_NAME'].RoleName" --output text
```

## Troubleshooting

| What you see | Cause | Fix |
|---|---|---|
| `Unsupported region: ...` | `training.s3_region` is not in `IMAGE_REGISTRY_ACCOUNTS`, and `deploy.image_uri` is not set. | Set `deploy.image_uri` to a `sagemaker-xgboost` ECR image in your region. Or set `AWS_REGION` to a region in `IMAGE_REGISTRY_ACCOUNTS`, then run `source .ltr.env` again. |
| `AccessDenied` for `iam:PassRole` | The runner may not pass the execution role to SageMaker. | Attach the runner policy from [Give the runner its permissions](#give-the-runner-its-permissions). It allows `iam:PassRole` on `$LTR_ROLE_ARN`. |
| `Aws::SSM::Errors::ParameterNotFound` | A required SSM parameter is missing at its configured path. During training these are `all_features` and `hyperparameters`. At deploy these include `feature_store_features` when the feature store is included. | Run `ltr:optimize`, then `ltr:train`. |
| `SSM is enabled but all_features not found in SSM` | The gem reads both parameters (`all_features`, `hyperparameters`), but `all_features` contains JSON `null`. | Run `ltr:optimize`, then `ltr:train`. |
| `SSM is enabled but hyperparameters not found in SSM` | The gem reads both parameters (`all_features`, `hyperparameters`). `all_features` holds a list, but `hyperparameters` contains JSON `null`. The gem checks `all_features` first, so a `null` there gives the row above. | Run `ltr:optimize`, then `ltr:train`. |
| `InstallModuleError` or a pip error in the endpoint log, then status `Failed` | The container runs `pip install` for `code/requirements.txt` when it starts, and the install fails. PyPI may be unreachable from the endpoint, or `xgboost==3.2.0` may not install over the image's pins. | Read the pip error with `aws logs tail "/aws/sagemaker/Endpoints/$LTR_ENDPOINT"`. Fix the cause, then run `ltr:train` again. SageMaker keeps the old endpoint config serving when an update fails. |
| The endpoint status is `Failed` | The role cannot read the model from S3 or pull the image from ECR. | Run `aws logs tail "/aws/sagemaker/Endpoints/$LTR_ENDPOINT"` and `aws sagemaker describe-endpoint --endpoint-name "$LTR_ENDPOINT" --query FailureReason`. Fix the execution role policy. |
| The SSO token expires during the endpoint wait | The wait can last up to about an hour. | Sign in again, then run `ltr:train` again. Each run makes a new model and config. |
| `Faraday::ConnectionFailed` after 5 tries, with 100 seconds of waits between attempts, plus the time each attempt takes | The runner cannot reach the URL in `ubi_data_loader.opensearch.url`. The error names the host and port but not the key. A VPC domain is one cause. | Check `ubi_data_loader.opensearch.url`. Run from a machine in the VPC, or use a public domain with an IP rule. The old dataset and model stay in place. |
| `ltr:aggregate` ends without a line saying it wrote the dataset | The command filters for `ltr:aggregate`, which hides warnings such as `OpenSearch request failed`. | Rerun the `ltr:aggregate` command without the `grep` and `sed` pipes to see the full output. |
| `Timeout waiting for endpoint` | The endpoint was not `InService` after about an hour. | Read `describe-endpoint` and the endpoint logs. The usual cause is a failed image pull. |
