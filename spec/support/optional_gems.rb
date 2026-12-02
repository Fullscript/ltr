# frozen_string_literal: true

OPTIONAL_GEM_TAGS = {
  aws_s3: "aws-sdk-s3",
  aws_sagemaker: "aws-sdk-sagemaker",
  aws_sagemakerruntime: "aws-sdk-sagemakerruntime",
  aws_ssm: "aws-sdk-ssm",
  opensearch: "opensearch-ruby",
  sqlite3: "sqlite3",
}.freeze

RSpec.configure do |config|
  OPTIONAL_GEM_TAGS.each do |tag, gem_name|
    if Gem.loaded_specs.key?(gem_name)
      config.before(:context, tag) { Ltr::OptionalDependency.require!(gem_name) }
    else
      config.filter_run_excluding(tag)
    end
  end
end
