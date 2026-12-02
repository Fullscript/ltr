# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::ConfigValidator do
  def validate(config_hash)
    described_class.new(config_hash).validate!
  end

  def valid_core
    { "model" => { "name" => "test", "hyperparameters" => {} }, "training" => { "modelling_dataset_path" => "data.csv" } }
  end

  def valid_rate(overrides = {})
    { "name" => "cvr", "numerator" => "purchase_count", "weight" => 1.0, "nu" => 50.0 }.merge(overrides)
  end

  def validate_dataset_builder(dataset_builder)
    validate(
      "model" => { "name" => "test", "hyperparameters" => {} },
      "training" => { "modelling_dataset_path" => "data.csv" },
      "dataset_builder" => dataset_builder
    )
  end

  def validate_optimization(optimization)
    validate(
      "model" => { "name" => "test", "hyperparameters" => {} },
      "training" => { "modelling_dataset_path" => "data.csv" },
      "optimization" => optimization
    )
  end

  def validate_dataset_aggregation(dataset_aggregation)
    validate(
      "model" => { "name" => "test", "hyperparameters" => {} },
      "training" => { "modelling_dataset_path" => "data.csv" },
      "dataset_aggregation" => dataset_aggregation
    )
  end

  it "accepts a minimal valid configuration" do
    expect {
      validate(
        "model" => { "name" => "test", "hyperparameters" => {} },
        "training" => { "modelling_dataset_path" => "data.csv" },
        "evaluation" => { "metrics" => ["ndcg"] }
      )
    }.not_to raise_error
  end

  it "accepts a numeric min_relevance_percentile" do
    expect {
      validate("evaluation" => { "metrics" => ["ndcg"], "min_relevance_percentile" => 60 })
    }.not_to raise_error
  end

  it "raises when min_relevance_percentile is not numeric" do
    expect {
      validate("evaluation" => { "metrics" => ["ndcg"], "min_relevance_percentile" => "60" })
    }.to raise_error(Ltr::ConfigurationError, /min_relevance_percentile must be numeric and between 0 and 100 exclusive/)
  end

  it "raises when min_relevance_percentile is out of range" do
    expect {
      validate("evaluation" => { "metrics" => ["ndcg"], "min_relevance_percentile" => 100 })
    }.to raise_error(Ltr::ConfigurationError, /min_relevance_percentile must be numeric and between 0 and 100 exclusive/)
  end

  it "accepts both min_relevance_grade and min_relevance_percentile" do
    expect {
      validate(
        "evaluation" => {
          "metrics" => ["ndcg"],
          "min_relevance_grade" => 1,
          "min_relevance_percentile" => 60,
        }
      )
    }.not_to raise_error
  end

  [["NDCG@5", "ndcg@5"], ["ndcg@5", "NDCG@5"]].each do |deploy_metric, listed_metric|
    it "accepts deploy.metric #{deploy_metric} when evaluation.metrics lists #{listed_metric}" do
      expect {
        validate(
          "model" => { "name" => "test", "hyperparameters" => {} },
          "training" => { "modelling_dataset_path" => "data.csv" },
          "evaluation" => { "metrics" => [listed_metric] },
          "deploy" => {
            "enabled" => true,
            "metric" => deploy_metric,
            "minimum_metric_value" => 0.5,
            "execution_role" => "arn:aws:iam::123456789012:role/r",
            "sagemaker_bucket" => "some-bucket",
          }
        )
      }.not_to raise_error
    end
  end

  it "raises when deploy metric is not listed in evaluation metrics" do
    expect {
      validate(
        "model" => { "name" => "test", "hyperparameters" => {} },
        "training" => { "modelling_dataset_path" => "data.csv" },
        "evaluation" => { "metrics" => ["ndcg"] },
        "deploy" => {
          "enabled" => true,
          "metric" => "mrr",
          "minimum_metric_value" => 0.5,
          "execution_role" => "arn:aws:iam::123456789012:role/r",
          "sagemaker_bucket" => "some-bucket",
        }
      )
    }.to raise_error(Ltr::ConfigurationError, /deploy\.metric 'mrr' must be listed in evaluation\.metrics/)
  end

  describe "deploy.local metric settings" do
    def validate_local(deploy)
      validate(valid_core.merge("deploy" => { "enabled" => false, "local" => true, "local_path" => "model.ubj" }.merge(deploy)))
    end

    it "accepts a metric and a numeric minimum" do
      expect { validate_local("metric" => "ndcg", "minimum_metric_value" => 0.5) }.not_to raise_error
    end

    it "raises when deploy.metric is missing" do
      expect { validate_local("minimum_metric_value" => 0.5) }
        .to raise_error(Ltr::ConfigurationError, /deploy\.metric is required when deploy\.enabled or deploy\.local is true/)
    end

    it "raises when deploy.minimum_metric_value is not numeric" do
      expect { validate_local("metric" => "ndcg", "minimum_metric_value" => "abc") }
        .to raise_error(Ltr::ConfigurationError, /deploy\.minimum_metric_value must be numeric when deploy\.enabled or deploy\.local is true \(got "abc"\)/)
    end

    it "raises when deploy.metric is not in evaluation.metrics" do
      expect {
        validate(
          valid_core.merge(
            "evaluation" => { "metrics" => ["mrr"] },
            "deploy" => { "enabled" => false, "local" => true, "local_path" => "model.ubj", "metric" => "ndcg", "minimum_metric_value" => 0.5 }
          )
        )
      }.to raise_error(Ltr::ConfigurationError, /deploy\.metric 'ndcg' must be listed in evaluation\.metrics/)
    end

    it "checks no metric when deploy.local and deploy.enabled are both false" do
      expect {
        validate(valid_core.merge("deploy" => { "enabled" => false, "local" => false, "local_path" => "model.ubj" }))
      }.not_to raise_error
    end
  end

  describe "deploy.enabled AWS settings" do
    def validate_deploy(deploy)
      validate(
        "model" => { "name" => "test", "hyperparameters" => {} },
        "training" => { "modelling_dataset_path" => "data.csv" },
        "deploy" => { "enabled" => true, "metric" => "ndcg", "minimum_metric_value" => 0.5 }.merge(deploy)
      )
    end

    it "accepts a configured role and bucket" do
      expect {
        validate_deploy("execution_role" => "arn:aws:iam::123456789012:role/r", "sagemaker_bucket" => "some-bucket")
      }.not_to raise_error
    end

    it "does not check them when deploy.enabled is false" do
      expect { validate_deploy("enabled" => false) }.not_to raise_error
    end

    it "raises when deploy.execution_role is blank" do
      expect { validate_deploy("execution_role" => nil, "sagemaker_bucket" => "some-bucket") }
        .to raise_error(Ltr::ConfigurationError, /deploy\.execution_role is required/)
    end

    it "raises when deploy.sagemaker_bucket is blank" do
      expect { validate_deploy("execution_role" => "arn:aws:iam::123456789012:role/r", "sagemaker_bucket" => nil) }
        .to raise_error(Ltr::ConfigurationError, /deploy\.sagemaker_bucket is required/)
    end

    describe "deploy.image_uri" do
      def validate_image_uri(image_uri)
        validate_deploy(
          "execution_role" => "arn:aws:iam::123456789012:role/r", "sagemaker_bucket" => "some-bucket",
          "image_uri" => image_uri
        )
      end

      it "accepts a string, an empty string and nil" do
        ["123456789012.dkr.ecr.eu-west-1.amazonaws.com/my-inference:1", "", nil].each do |image_uri|
          expect { validate_image_uri(image_uri) }.not_to raise_error
        end
      end

      it "raises when deploy.image_uri is a number" do
        expect { validate_image_uri(123) }
          .to raise_error(Ltr::ConfigurationError, "deploy.image_uri must be a string (got 123)")
      end

      it "raises when deploy.image_uri is a list" do
        expect { validate_image_uri(["a"]) }
          .to raise_error(Ltr::ConfigurationError, 'deploy.image_uri must be a string (got ["a"])')
      end
    end
  end

  it "raises when deploy.local is true without local_path" do
    expect {
      validate(
        "model" => { "name" => "test", "hyperparameters" => {} },
        "training" => { "modelling_dataset_path" => "data.csv" },
        "deploy" => { "local" => true }
      )
    }.to raise_error(Ltr::ConfigurationError, /deploy\.local_path is required when deploy\.local is true/)
  end

  it "raises when SSM is enabled without parameter paths" do
    expect {
      validate(
        "model" => { "name" => "test", "hyperparameters" => {} },
        "training" => { "modelling_dataset_path" => "data.csv" },
        "ssm" => { "enabled" => true }
      )
    }.to raise_error(Ltr::ConfigurationError, /ssm\.all_features_param_path is required/)
  end

  describe "ssm.enabled warning" do
    let(:ssm_paths) do
      {
        "all_features_param_path" => "/ltr/all_features",
        "feature_store_features_param_path" => "/ltr/feature_store_features",
        "hyperparameters_param_path" => "/ltr/hyperparameters",
      }
    end

    before { allow(Ltr.config.logger).to receive(:warn) }

    it "warns that only the unquoted boolean true turns SSM on when ssm.enabled is the string true" do
      validate(valid_core.merge("ssm" => ssm_paths.merge("enabled" => "true")))

      expect(Ltr.config.logger).to have_received(:warn).with(/ssm\.enabled is "true".*Only the unquoted boolean true turns SSM on/)
    end

    [true, false, nil].each do |value|
      it "does not warn when ssm.enabled is #{value.inspect}" do
        validate(valid_core.merge("ssm" => ssm_paths.merge("enabled" => value)))

        expect(Ltr.config.logger).not_to have_received(:warn)
      end
    end
  end

  it "raises when model.name is blank" do
    expect {
      validate(valid_core.merge("model" => { "name" => "" }))
    }.to raise_error(Ltr::ConfigurationError, "model.name is required")
  end

  it "raises when model.hyperparameters is not a hash" do
    expect {
      validate(valid_core.merge("model" => { "name" => "test", "hyperparameters" => [0.1] }))
    }.to raise_error(Ltr::ConfigurationError, "model.hyperparameters must be a hash")
  end

  it "raises when training.modelling_dataset_path is blank" do
    expect {
      validate(valid_core.merge("training" => { "modelling_dataset_path" => "" }))
    }.to raise_error(Ltr::ConfigurationError, "training.modelling_dataset_path is required")
  end

  it "raises when evaluation.metrics is empty" do
    expect {
      validate(valid_core.merge("evaluation" => { "metrics" => [] }))
    }.to raise_error(Ltr::ConfigurationError, "evaluation.metrics must be a non-empty array")
  end

  it "raises when deploy is enabled without a metric" do
    expect {
      validate(valid_core.merge("deploy" => { "enabled" => true, "execution_role" => "arn:aws:iam::123456789012:role/r", "sagemaker_bucket" => "some-bucket" }))
    }.to raise_error(Ltr::ConfigurationError, "deploy.metric is required when deploy.enabled or deploy.local is true")
  end

  it "raises when minimum_metric_value is not numeric and evaluation.metrics is absent" do
    expect {
      validate(
        valid_core.except("evaluation").merge(
          "deploy" => { "enabled" => true, "execution_role" => "arn:aws:iam::123456789012:role/r", "sagemaker_bucket" => "some-bucket", "metric" => "ndcg", "minimum_metric_value" => "high" }
        )
      )
    }.to raise_error(Ltr::ConfigurationError, /deploy\.minimum_metric_value must be numeric.*"high"/)
  end

  it "raises when deploy is enabled and minimum_metric_value is not numeric" do
    expect {
      validate(
        valid_core.merge(
          "evaluation" => { "metrics" => ["ndcg"] },
          "deploy" => { "enabled" => true, "execution_role" => "arn:aws:iam::123456789012:role/r", "sagemaker_bucket" => "some-bucket", "metric" => "ndcg", "minimum_metric_value" => "high" }
        )
      )
    }.to raise_error(Ltr::ConfigurationError, /deploy\.minimum_metric_value must be numeric.*"high"/)
  end

  it "accepts a numeric string for deploy.minimum_metric_value" do
    expect {
      validate(
        valid_core.merge(
          "evaluation" => { "metrics" => ["ndcg"] },
          "deploy" => { "enabled" => true, "execution_role" => "arn:aws:iam::123456789012:role/r", "sagemaker_bucket" => "some-bucket", "metric" => "ndcg", "minimum_metric_value" => "0.5" }
        )
      )
    }.not_to raise_error
  end

  it "accepts a valid conversion_rate_targets configuration" do
    expect {
      validate_dataset_builder("conversion_rate_targets" => [valid_rate])
    }.not_to raise_error
  end

  it "accepts the config a host passes to Ltr::Ubi, with only the three field names under dataset_builder" do
    expect {
      validate("dataset_builder" => { "hit_ids_field" => "hits", "query_id_field" => "q", "doc_id_field" => "d" })
    }.not_to raise_error
  end

  it "accepts conversion_features when there are no conversion_rate_targets" do
    expect {
      validate_dataset_builder(
        "conversion_rate_targets" => nil,
        "conversion_features" => [{ "name" => "cart_rate", "numerator" => "add_to_cart_count", "denominator" => "view_count" }]
      )
    }.not_to raise_error
  end

  it "raises when conversion_rate_targets is an empty array" do
    expect {
      validate_dataset_builder("conversion_rate_targets" => [])
    }.to raise_error(Ltr::ConfigurationError, /conversion_rate_targets must be a non-empty array/)
  end

  it "raises when a rate is not a hash" do
    expect {
      validate_dataset_builder("conversion_rate_targets" => ["ctr"])
    }.to raise_error(Ltr::ConfigurationError, /entries must be hashes/)
  end

  it "raises when a rate is missing numerator" do
    expect {
      validate_dataset_builder("conversion_rate_targets" => [valid_rate("numerator" => nil)])
    }.to raise_error(Ltr::ConfigurationError, /numerator is required/)
  end

  it "raises when a rate is missing a name" do
    expect {
      validate_dataset_builder("conversion_rate_targets" => [valid_rate("name" => nil)])
    }.to raise_error(Ltr::ConfigurationError, /missing a name/)
  end

  it "raises when a rate's weight is not numeric" do
    expect {
      validate_dataset_builder("conversion_rate_targets" => [valid_rate("weight" => "high")])
    }.to raise_error(Ltr::ConfigurationError, /weight must be numeric/)
  end

  it "raises when a rate's weight is negative" do
    expect {
      validate_dataset_builder("conversion_rate_targets" => [valid_rate("weight" => -1.0)])
    }.to raise_error(Ltr::ConfigurationError, /weight must be numeric and non-negative/)
  end

  it "raises when a rate's nu is zero or negative" do
    expect {
      validate_dataset_builder("conversion_rate_targets" => [valid_rate("nu" => 0)])
    }.to raise_error(Ltr::ConfigurationError, /nu must be greater than 0/)
  end

  it "raises when a rate's denominator is not a string" do
    expect {
      validate_dataset_builder("conversion_rate_targets" => [valid_rate("denominator" => 123)])
    }.to raise_error(Ltr::ConfigurationError, /denominator must be a string/)
  end

  it "raises when a rate's allow_invariant_violation is not a boolean" do
    expect {
      validate_dataset_builder("conversion_rate_targets" => [valid_rate("allow_invariant_violation" => "yes")])
    }.to raise_error(Ltr::ConfigurationError, /allow_invariant_violation must be true or false/)
  end

  it "accepts a valid min_documents_per_query" do
    expect {
      validate_dataset_builder("min_documents_per_query" => 3)
    }.not_to raise_error
  end

  it "raises when min_documents_per_query is not a positive integer" do
    expect {
      validate_dataset_builder("min_documents_per_query" => 0)
    }.to raise_error(Ltr::ConfigurationError, /min_documents_per_query must be a positive integer/)
  end

  it "accepts a valid debug_mode" do
    expect {
      validate_dataset_builder("debug_mode" => true)
    }.not_to raise_error
  end

  it "raises when debug_mode is not a boolean" do
    expect {
      validate_dataset_builder("debug_mode" => "yes")
    }.to raise_error(Ltr::ConfigurationError, /debug_mode must be true or false/)
  end

  it "accepts a negative_downsample_ratio with cascade_cutoff off" do
    expect {
      validate_dataset_builder("cascade_cutoff" => false, "negative_downsample_ratio" => 2.5)
    }.not_to raise_error
  end

  it "raises when cascade_cutoff is not a boolean" do
    expect {
      validate_dataset_builder("cascade_cutoff" => "no")
    }.to raise_error(Ltr::ConfigurationError, /cascade_cutoff must be true or false/)
  end

  it "raises when negative_downsample_ratio is not a positive number" do
    expect {
      validate_dataset_builder("cascade_cutoff" => false, "negative_downsample_ratio" => 0)
    }.to raise_error(Ltr::ConfigurationError, /negative_downsample_ratio must be a positive number/)
  end

  it "raises when a conversion feature is named split" do
    expect {
      validate_dataset_builder("conversion_features" => [
        { "name" => "split", "numerator" => "purchase_count", "denominator" => "view_count" },
      ])
    }.to raise_error(Ltr::ConfigurationError, /conversion_features name 'split' collides with a dataset column/)
  end

  it "raises when a conversion feature is named label" do
    expect {
      validate_dataset_builder("conversion_features" => [
        { "name" => "label", "numerator" => "purchase_count", "denominator" => "view_count" },
      ])
    }.to raise_error(Ltr::ConfigurationError, /conversion_features name 'label' collides with a dataset column/)
  end

  it "raises when a conversion feature takes the configured query or doc id field name" do
    dataset_builder = {
      "query_id_field" => "search_query",
      "doc_id_field" => "product_id",
      "conversion_features" => [
        { "name" => "product_id", "numerator" => "purchase_count", "denominator" => "view_count" },
      ],
    }

    expect { validate_dataset_builder(dataset_builder) }
      .to raise_error(Ltr::ConfigurationError, /conversion_features name 'product_id' collides with a dataset column/)
  end

  it "raises when a conversion feature takes the default query id name" do
    expect {
      validate_dataset_builder("conversion_features" => [
        { "name" => "query_id", "numerator" => "purchase_count", "denominator" => "view_count" },
      ])
    }.to raise_error(Ltr::ConfigurationError, /conversion_features name 'query_id' collides with a dataset column/)
  end

  it "raises when negative_downsample_ratio is set with the cascade cut-off on" do
    expect {
      validate_dataset_builder("negative_downsample_ratio" => 2)
    }.to raise_error(Ltr::ConfigurationError, /negative_downsample_ratio requires cascade_cutoff: false/)
  end

  Ltr::ConfigValidator::AGGREGATION_ENGINES.each do |engine|
    it "accepts #{engine} as an aggregation_engine" do
      expect {
        validate_dataset_builder("aggregation_engine" => engine)
      }.not_to raise_error
    end
  end

  it "raises when aggregation_engine is not a known engine" do
    expect {
      validate_dataset_builder("aggregation_engine" => "duckdb")
    }.to raise_error(Ltr::ConfigurationError, /aggregation_engine must be one of ruby, sqlite \(got "duckdb"\)/)
  end

  it "accepts split_ratios that name every split and sum to 1" do
    expect {
      validate_dataset_builder("split_ratios" => { "train" => 0.7, "val" => 0.15, "test" => 0.15 })
    }.not_to raise_error
  end

  it "raises when split_ratios is not a hash" do
    expect {
      validate_dataset_builder("split_ratios" => 0.7)
    }.to raise_error(Ltr::ConfigurationError, /dataset_builder\.split_ratios must be a hash/)
  end

  {
    "training.early_stopping_split" => ["training", { "modelling_dataset_path" => "data.csv" }],
    "evaluation.split" => ["evaluation", { "metrics" => ["ndcg"] }],
    "optimization.split" => ["optimization", {}],
  }.each do |key, (section, base)|
    it "accepts a known split for #{key}" do
      expect {
        validate(
          "model" => { "name" => "test", "hyperparameters" => {} },
          "training" => { "modelling_dataset_path" => "data.csv" },
          section => base.merge(key.split(".").last => "val")
        )
      }.not_to raise_error
    end

    it "raises when #{key} names a split that does not exist" do
      expect {
        validate(
          "model" => { "name" => "test", "hyperparameters" => {} },
          "training" => { "modelling_dataset_path" => "data.csv" },
          section => base.merge(key.split(".").last => "holdout")
        )
      }.to raise_error(
        Ltr::ConfigurationError,
        /#{Regexp.escape(key)} must be one of train, val, test \(got "holdout"\)/
      )
    end
  end

  it "accepts a known feature selection strategy" do
    expect {
      validate_optimization("feature_selection" => { "strategy" => "importance_ranked" })
    }.not_to raise_error
  end

  it "accepts an optimization block with no feature_selection key" do
    expect { validate_optimization({}) }.not_to raise_error
  end

  it "raises when the feature selection strategy is unknown" do
    expect {
      validate_optimization("feature_selection" => { "strategy" => "recursive" })
    }.to raise_error(
      Ltr::ConfigurationError,
      /optimization\.feature_selection\.strategy must be one of greedy_backward, importance_ranked, rfe \(got "recursive"\)/
    )
  end

  it "accepts a valid bayesian optimizer setup" do
    expect {
      validate_optimization("n_init" => 5, "bayesian_optimizer" => { "noise_variance" => 0.2, "candidates_per_iteration" => 100 })
    }.not_to raise_error
  end

  it "validates the same optimizer options that OptimizeHyperparameters runs with" do
    optimization = { "n_init" => 3, "bayesian_optimizer" => { "candidates_per_iteration" => 7 } }
    allow(Ltr::Optimize::BayesianOptimizer).to receive(:validate!).and_call_original

    validate_optimization(optimization)

    expect(Ltr::Optimize::BayesianOptimizer).to have_received(:validate!)
      .with(Ltr::Optimize::OptimizeHyperparameters.optimizer_options(optimization))
  end

  it "raises at load when iterations is blank" do
    expect { validate_optimization("iterations" => nil) }
      .to raise_error(Ltr::ConfigurationError, /iterations must be an integer of at least 0/)
  end

  it "raises at load when a bayesian_optimizer noise_variance is negative" do
    expect { validate_optimization("bayesian_optimizer" => { "noise_variance" => -0.1 }) }
      .to raise_error(Ltr::ConfigurationError, /noise_variance must be a number of at least 0/)
  end

  it "raises at load when metric_to_optimize is misspelled" do
    expect { validate_optimization("metric_to_optimize" => "ndgc@12") }
      .to raise_error(Ltr::ConfigurationError, /optimization\.metric_to_optimize must be one of/)
  end

  it "accepts a valid metric_to_optimize and search space" do
    expect {
      validate_optimization(
        "metric_to_optimize" => "ndcg@12",
        "hyperparameter_search_space" => { "max_depth" => { "min" => 3, "max" => 10 }, "gamma" => { "min" => 0, "max" => 5.0 } }
      )
    }.not_to raise_error
  end

  it "raises at load when a search space entry has no min" do
    expect { validate_optimization("hyperparameter_search_space" => { "max_depth" => { "max" => 10 } }) }
      .to raise_error(Ltr::ConfigurationError, /optimization\.hyperparameter_search_space\.max_depth\.min must be a number/)
  end

  it "raises at load when search space bounds are reversed" do
    expect { validate_optimization("hyperparameter_search_space" => { "max_depth" => { "min" => 10, "max" => 3 } }) }
      .to raise_error(Ltr::ConfigurationError, /max_depth min must be at most max/)
  end

  it "raises when optimization.n_init is blank" do
    expect { validate_optimization("n_init" => nil) }.to raise_error(Ltr::ConfigurationError, /n_init must be an integer of at least 1/)
  end

  it "raises when candidates_per_iteration is below 1" do
    expect {
      validate_optimization("bayesian_optimizer" => { "candidates_per_iteration" => 0 })
    }.to raise_error(Ltr::ConfigurationError, /candidates_per_iteration must be an integer of at least 1/)
  end

  it "accepts a valid dataset_aggregation block" do
    expect {
      validate_dataset_aggregation("staging_root" => "/mnt/scratch", "sqlite" => { "cache_size_mb" => 512, "page_size" => 16_384 })
    }.not_to raise_error
  end

  it "accepts an empty dataset_aggregation block" do
    expect { validate_dataset_aggregation({}) }.not_to raise_error
  end

  it "raises when dataset_aggregation is not a hash" do
    expect {
      validate_dataset_aggregation("/mnt/scratch")
    }.to raise_error(Ltr::ConfigurationError, /dataset_aggregation must be a hash/)
  end

  it "raises when dataset_aggregation.sqlite is not a hash" do
    expect {
      validate_dataset_aggregation("sqlite" => 256)
    }.to raise_error(Ltr::ConfigurationError, /dataset_aggregation\.sqlite must be a hash/)
  end

  it "raises when cache_size_mb is not a positive integer" do
    expect {
      validate_dataset_aggregation("sqlite" => { "cache_size_mb" => 0 })
    }.to raise_error(Ltr::ConfigurationError, /sqlite\.cache_size_mb must be a positive integer/)
  end

  it "raises when page_size is not a power of two" do
    expect {
      validate_dataset_aggregation("sqlite" => { "page_size" => 5000 })
    }.to raise_error(Ltr::ConfigurationError, /page_size must be a power of two between 512 and 65536/)
  end

  it "raises when page_size is out of range" do
    expect {
      validate_dataset_aggregation("sqlite" => { "page_size" => 256 })
    }.to raise_error(Ltr::ConfigurationError, /page_size must be a power of two between 512 and 65536/)
  end

  context "with label_transformer settings" do
    it "accepts valid per-query settings" do
      expect {
        validate("label_transformer" => { "class" => "Ltr::DatasetAggregation::PerQueryMinMaxLabelTransformer", "range" => [1, 32] })
      }.not_to raise_error
    end

    it "ignores the settings of a transformer that is not per-query" do
      expect {
        validate("label_transformer" => { "class" => "Ltr::DatasetAggregation::SqrtLabelTransformer", "groups" => 1 })
      }.not_to raise_error
    end

    it "raises at config load when k-means groups is below 2" do
      expect {
        validate("label_transformer" => { "class" => "Ltr::DatasetAggregation::PerQueryKMeansLabelTransformer", "groups" => 1 })
      }.to raise_error(Ltr::ConfigurationError, /label_transformer.groups must be an integer of at least 2/)
    end

    it "raises at config load when the min-max range is not 0 <= low < high" do
      expect {
        validate("label_transformer" => { "class" => "Ltr::DatasetAggregation::PerQueryMinMaxLabelTransformer", "range" => [-1, 1] })
      }.to raise_error(Ltr::ConfigurationError, /label_transformer.range must be \[low, high\] with 0 <= low < high/)
    end
  end

  context "with label_quantiles" do
    let(:quantile_transformer) { { "class" => "Ltr::DatasetAggregation::QuantileLabelTransformer" } }

    def validate_label_quantiles(value, transformer: quantile_transformer)
      validate("dataset_builder" => { "label_quantiles" => value }, "label_transformer" => transformer)
    end

    it "accepts 3 with the quantile transformer" do
      expect { validate_label_quantiles(3) }.not_to raise_error
    end

    [2, 0, -1, 2.5, "10", true].each do |value|
      it "raises when label_quantiles is #{value.inspect} with the quantile transformer" do
        expect { validate_label_quantiles(value) }
          .to raise_error(Ltr::ConfigurationError, /dataset_builder.label_quantiles must be an integer of at least 3/)
      end
    end

    it "accepts a missing label_quantiles with the quantile transformer" do
      expect { validate("dataset_builder" => {}, "label_transformer" => quantile_transformer) }.not_to raise_error
    end

    it "raises for a subclass of the quantile transformer" do
      stub_const("TestQuantileTransformer", Class.new(Ltr::DatasetAggregation::QuantileLabelTransformer))

      expect { validate_label_quantiles(2, transformer: { "class" => "TestQuantileTransformer" }) }
        .to raise_error(Ltr::ConfigurationError, /dataset_builder.label_quantiles must be an integer of at least 3/)
    end

    it "ignores label_quantiles when the transformer is not the quantile transformer" do
      expect {
        validate_label_quantiles(2, transformer: { "class" => "Ltr::DatasetAggregation::SqrtLabelTransformer" })
      }.not_to raise_error
    end
  end

  describe "unknown keys" do
    before { allow(Ltr.config.logger).to receive(:warn) }

    it "warns for a typo in a gem-owned section and still loads" do
      validate(valid_core.merge("ssm" => { "enable" => true }))

      expect(Ltr.config.logger).to have_received(:warn).with(/Unknown config key `ssm\.enable`/)
    end

    it "warns for a nested unknown key" do
      validate(valid_core.merge("optimization" => { "bayesian_optimizer" => { "ei_xii" => 0.5 } }))

      expect(Ltr.config.logger).to have_received(:warn).with(/Unknown config key `optimization\.bayesian_optimizer\.ei_xii`/)
    end

    it "warns for an unknown top-level key" do
      validate(valid_core.merge("host_setting" => 1))

      expect(Ltr.config.logger).to have_received(:warn).with(/Unknown config key `host_setting`/)
    end

    it "warns once per unknown key" do
      validate(valid_core.merge("deploy" => { "locall" => true, "enabld" => false }))

      expect(Ltr.config.logger).to have_received(:warn).with(/`deploy\.locall`/).once
      expect(Ltr.config.logger).to have_received(:warn).with(/`deploy\.enabld`/).once
    end

    it "does not warn for any key in the example config" do
      example_path = File.expand_path("../../lib/ltr/configuration/example_config.yml", __dir__)
      example = YAML.safe_load(ERB.new(File.read(example_path)).result)

      validate(example)

      expect(Ltr.config.logger).not_to have_received(:warn)
    end

    it "does not warn for the optimizer keys that BayesianOptimizer reads" do
      validate(valid_core.merge("optimization" => { "bayesian_optimizer" => { "candidates_per_iteration" => 10, "noise_variance" => 0.1, "ei_xi" => 0.5 } }))

      expect(Ltr.config.logger).not_to have_received(:warn)
    end

    %w[optimization dataset_builder].each do |section|
      it "warns for the removed #{section}.random_seed key" do
        validate(valid_core.merge(section => { "random_seed" => 5 }))

        expect(Ltr.config.logger).to have_received(:warn).with(/Unknown config key `#{section}\.random_seed`/)
      end
    end

    it "does not warn for the top-level seed" do
      validate(valid_core.merge("seed" => 42))

      expect(Ltr.config.logger).not_to have_received(:warn)
    end

    it "does not warn for a seed in model.hyperparameters" do
      validate(valid_core.merge("model" => valid_core["model"].merge("hyperparameters" => { "seed" => 1 })))

      expect(Ltr.config.logger).not_to have_received(:warn)
    end

    %w[queries_fields events_fields].each do |key|
      it "warns for the removed ubi_data_loader key #{key}" do
        validate(valid_core.merge("ubi_data_loader" => { key => ["query_id"] }))

        expect(Ltr.config.logger).to have_received(:warn).with(/Unknown config key `ubi_data_loader\.#{key}`/)
      end
    end

    %w[iterations n_init seed].each do |key|
      it "warns for the removed bayesian_optimizer key #{key}" do
        validate(valid_core.merge("optimization" => { "bayesian_optimizer" => { key => 1 } }))

        expect(Ltr.config.logger).to have_received(:warn).with(/Unknown config key `optimization\.bayesian_optimizer\.#{key}`/)
      end
    end

    it "does not warn for a key that a custom label transformer reads" do
      validate(valid_core.merge("label_transformer" => { "class" => "Host::BucketLabelTransformer", "buckets" => 4 }))

      expect(Ltr.config.logger).not_to have_received(:warn)
    end

    it "warns for a typo in a built-in label transformer section" do
      validate(valid_core.merge("label_transformer" => { "class" => "Ltr::DatasetAggregation::PerQueryMinMaxLabelTransformer", "rangee" => [1, 32] }))

      expect(Ltr.config.logger).to have_received(:warn).with(/Unknown config key `label_transformer\.rangee`/)
    end

    it "warns for the renamed k-means key levels and the transformer uses the default groups" do
      label_transformer = { "class" => "Ltr::DatasetAggregation::PerQueryKMeansLabelTransformer", "levels" => 8 }

      validate(valid_core.merge("label_transformer" => label_transformer))

      expect(Ltr.config.logger).to have_received(:warn).with(/Unknown config key `label_transformer\.levels`/)
      expect(Ltr::DatasetAggregation::PerQueryKMeansLabelTransformer.settings_from(label_transformer)[:groups]).to eq(5)
    end

    it "does not look inside pass-through hashes" do
      validate(
        valid_core.merge(
          "model" => { "name" => "test", "hyperparameters" => { "any_xgboost_param" => 1 } },
          "optimization" => { "hyperparameter_search_space" => { "any_param" => { "min" => 1, "max" => 2 } } },
          "dataset_builder" => { "split_ratios" => { "train" => 0.7, "val" => 0.15, "test" => 0.15 } }
        )
      )

      expect(Ltr.config.logger).not_to have_received(:warn)
    end
  end

  describe "#validate_aggregation!" do
    let(:rate_targets) do
      [
        { "name" => "ctr", "numerator" => "view_count", "denominator" => "impression_count", "weight" => 1.0, "nu" => 1.0 },
        { "name" => "cvr", "numerator" => "purchase_count", "denominator" => "view_count", "weight" => 1.0, "nu" => 1.0 },
      ]
    end
    let(:dataset_builder) { { "conversion_rate_targets" => rate_targets } }

    def validate_aggregation
      described_class.new("dataset_builder" => dataset_builder).validate_aggregation!
    end

    it "accepts rate targets and conversion features built on a rate target action or on impressions" do
      dataset_builder["conversion_features"] = [
        { "name" => "purchase_rate", "numerator" => "purchase_count", "denominator" => "impression_count" },
      ]

      expect { validate_aggregation }.not_to raise_error
    end

    [nil, []].each do |value|
      it "raises when conversion_rate_targets is #{value.inspect}" do
        dataset_builder["conversion_rate_targets"] = value

        expect { validate_aggregation }
          .to raise_error(Ltr::ConfigurationError, /dataset_builder.conversion_rate_targets must be a non-empty array/)
      end
    end

    it "raises when there is no dataset_builder block" do
      expect { described_class.new({}).validate_aggregation! }
        .to raise_error(Ltr::ConfigurationError, /conversion_rate_targets must be a non-empty array/)
    end

    it "raises when a conversion feature numerator is not a cascade action" do
      dataset_builder["conversion_features"] = [
        { "name" => "cart_rate", "numerator" => "add_to_cart_count", "denominator" => "purchase_count" },
      ]

      expect { validate_aggregation }
        .to raise_error(Ltr::ConfigurationError, /conversion_features 'cart_rate' numerator 'add_to_cart_count'.*purchase/)
    end

    it "raises when a conversion feature denominator is not a cascade action" do
      dataset_builder["conversion_features"] = [
        { "name" => "purchase_rate", "numerator" => "purchase_count", "denominator" => "scroll_count" },
      ]

      expect { validate_aggregation }
        .to raise_error(Ltr::ConfigurationError, /conversion_features 'purchase_rate' denominator 'scroll_count'.*purchase/)
    end

    it "is not run by validate!" do
      expect { validate("dataset_builder" => {}) }.not_to raise_error
    end

    describe "additional_qid_fields" do
      it "accepts names that are SQL keywords, because the sqlite engine quotes every config-derived column" do
        dataset_builder["additional_qid_fields"] = %w[order key match]

        expect { validate_aggregation }.not_to raise_error
      end

      it "accepts a qid field named like a bare cascade action" do
        dataset_builder["additional_qid_fields"] = ["view"]

        expect { validate_aggregation }.not_to raise_error
      end

      it "raises when it is not an array" do
        dataset_builder["additional_qid_fields"] = "market"

        expect { validate_aggregation }
          .to raise_error(Ltr::ConfigurationError, /dataset_builder.additional_qid_fields must be an array of strings/)
      end

      [7, :market].each do |entry|
        it "raises when an entry is the non-string #{entry.inspect}" do
          dataset_builder["additional_qid_fields"] = ["market", entry]

          expect { validate_aggregation }
            .to raise_error(Ltr::ConfigurationError, /dataset_builder.additional_qid_fields must be an array of strings/)
        end
      end

      ["Market", "market-id", "1market", "market name"].each do |name|
        it "raises for the name #{name.inspect}, which is not lowercase letters, digits and underscores" do
          dataset_builder["additional_qid_fields"] = [name]

          expect { validate_aggregation }
            .to raise_error(Ltr::ConfigurationError, /dataset_builder.additional_qid_fields '#{Regexp.escape(name)}' is not a usable column name/)
        end
      end

      %w[rn positives events qid user_query].each do |name|
        it "raises for the reserved name #{name}" do
          dataset_builder["additional_qid_fields"] = [name]

          expect { validate_aggregation }
            .to raise_error(Ltr::ConfigurationError, /dataset_builder.additional_qid_fields '#{name}' collides with a reserved column/)
        end
      end

      it "raises when a name is listed twice" do
        dataset_builder["additional_qid_fields"] = %w[market market]

        expect { validate_aggregation }
          .to raise_error(Ltr::ConfigurationError, /dataset_builder.additional_qid_fields lists 'market' more than once/)
      end

      it "raises when a name equals an action count column" do
        dataset_builder["additional_qid_fields"] = ["view_count"]

        expect { validate_aggregation }
          .to raise_error(Ltr::ConfigurationError, /dataset_builder.additional_qid_fields 'view_count' collides with the count column of the cascade action 'view'/)
      end
    end

    describe "cascade action columns" do
      def rate_target_action(action)
        dataset_builder["conversion_rate_targets"] = [
          { "name" => "rate", "numerator" => "#{action}_count", "denominator" => "impression_count", "weight" => 1.0, "nu" => 1.0 },
        ]
      end

      ["Add-To-Cart", "add to cart", "1click"].each do |action|
        it "raises for the action #{action.inspect}" do
          rate_target_action(action)

          expect { validate_aggregation }
            .to raise_error(Ltr::ConfigurationError, /dataset_builder.conversion_rate_targets cascade action column '#{Regexp.escape(action)}_count' is not a usable column name/)
        end
      end

      it "accepts an action named qid, because only its _count column is checked" do
        rate_target_action("qid")

        expect { validate_aggregation }.not_to raise_error
      end

      it "accepts an action that is a SQL keyword" do
        rate_target_action("order")

        expect { validate_aggregation }.not_to raise_error
      end
    end
  end
end
