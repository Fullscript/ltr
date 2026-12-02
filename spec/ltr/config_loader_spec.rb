# frozen_string_literal: true

require "spec_helper"
require "active_support/core_ext/object/deep_dup"

RSpec.describe Ltr::ConfigLoader do
  include_context "tmp_file_helper"

  let(:base_config) do
    {
      "model" => {
        "name" => "test_model",
        "type" => "xgboost",
        "hyperparameters" => { "learning_rate" => 0.1 },
      },
      "search_time_features" => ["feature1", "feature2"],
      "feature_store" => { "features" => ["feature3", "feature4"] },
      "training" => {
        "nthread" => 2,
        "modelling_dataset_path" => "modelling_dataset.csv",
        "s3_region" => "us-east-1",
      },
      "deploy" => { "local" => false, "local_path" => "model.ubj" },
      "evaluation" => { "metrics" => ["ndcg"] },
      "optimization" => { "metric_to_optimize" => "ndcg" },
    }
  end

  let(:override_config) do
    {
      "name" => "catalog--example",
      "model" => {
        "name" => "overridden_model",
        "hyperparameters" => { "learning_rate" => 0.05 },
      },
      "training" => { "nthread" => 4 },
    }
  end

  let(:base_file) { write_temp_yaml(base_config) }
  let(:override_file) { write_temp_yaml(override_config) }

  def write_temp_yaml(content)
    file = Tempfile.new(["config", ".yml"])
    file.write(content.to_yaml)
    file.rewind
    file
  end

  describe "initialize and config loading" do
    it "loads base config correctly" do
      config = Ltr::ConfigLoader.new(base_config_path: base_file.path)

      expect(config.model_name).to eq("test_model")
      expect(config.hyperparameters["learning_rate"]).to eq(0.1)
      expect(config.all_features).to contain_exactly("feature1", "feature2", "feature3", "feature4")
      expect(config.search_time_features).to contain_exactly("feature1", "feature2")
      expect(config.feature_store_features).to contain_exactly("feature3", "feature4")
      expect(config.config["training"]["nthread"]).to eq(2)
      expect(config.modelling_dataset_path).to eq(Ltr.config.root.join("modelling_dataset.csv").to_s)
      expect(config.s3_region).to eq("us-east-1")
      expect(config.local_deploy_enabled?).to be(false)
      expect(config.local_deploy_path).to end_with("model.ubj")
      expect(config.evaluation["metrics"]).to include("ndcg")
      expect(config.optimization["metric_to_optimize"]).to eq("ndcg")
    end

    it "loads and merges override config correctly" do
      config = Ltr::ConfigLoader.new(
        base_config_path: base_file.path,
        override_config_path: override_file.path
      )

      expect(config.name).to eq("catalog--example")
      expect(config.model_name).to eq("overridden_model")
      expect(config.hyperparameters["learning_rate"]).to eq(0.05)
      expect(config.all_features).to contain_exactly("feature1", "feature2", "feature3", "feature4")
      expect(config.search_time_features).to contain_exactly("feature1", "feature2")
      expect(config.feature_store_features).to contain_exactly("feature3", "feature4")
      expect(config.config["training"]["nthread"]).to eq(4)
      expect(config.modelling_dataset_path).to eq(Ltr.config.root.join("modelling_dataset.csv").to_s)
      expect(config.s3_region).to eq("us-east-1")
      expect(config.local_deploy_enabled?).to be(false)
      expect(config.local_deploy_path).to end_with("model.ubj")
      expect(config.evaluation["metrics"]).to include("ndcg")
      expect(config.optimization["metric_to_optimize"]).to eq("ndcg")
    end
  end

  describe "config files" do
    it "evaluates ERB so a value can come from an environment variable" do
      allow(ENV).to receive(:fetch).and_call_original
      allow(ENV).to receive(:fetch).with("LTR_TEST_BUCKET").and_return("bucket-from-env")
      file = write_temp_yaml(base_config.merge("deploy" => { "sagemaker_bucket" => "<%= ENV.fetch('LTR_TEST_BUCKET') %>" }))

      config = Ltr::ConfigLoader.new(base_config_path: file.path)

      expect(config.deploy["sagemaker_bucket"]).to eq("bucket-from-env")
    end

    it "resolves relative paths against Ltr.config.root" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "base.yml"), base_config.to_yaml)
        Ltr.config.root = dir

        config = Ltr::ConfigLoader.new(base_config_path: "base.yml")

        expect(config.base_config_path).to eq(Pathname.new(dir).join("base.yml"))
        expect(config.local_deploy_path).to eq(Pathname.new(dir).join("model.ubj").to_s)
      end
    end

    it "treats an empty override file as no overrides" do
      empty = write_temp_yaml(nil)

      config = Ltr::ConfigLoader.new(base_config_path: base_file.path, override_config_path: empty.path)

      expect(config.model_name).to eq("test_model")
    end

    describe "#modelling_dataset_path" do
      def path_for(dataset_path, root:)
        file = write_temp_yaml(base_config.deep_merge("training" => { "modelling_dataset_path" => dataset_path }))
        Ltr.config.root = root
        Ltr::ConfigLoader.new(base_config_path: file.path, validate: false).modelling_dataset_path
      end

      it "resolves a relative path against Ltr.config.root and leaves the other forms alone" do
        Dir.mktmpdir do |root|
          Dir.mktmpdir do |elsewhere|
            Dir.chdir(elsewhere) do
              {
                "/abs/data/ltr.csv" => "/abs/data/ltr.csv",
                "data/ltr.csv" => File.join(root, "data/ltr.csv"),
                "s3://bucket/ltr/ltr.csv" => "s3://bucket/ltr/ltr.csv",
                nil => nil,
              }.each do |configured, expected|
                expect(path_for(configured, root: root)).to eq(expected)
              end
            end
          end
        end
      end

      it "keeps a relative path under the working directory when root is the default" do
        config = Ltr::ConfigLoader.new(base_config_path: base_file.path)

        expect(config.modelling_dataset_path).to eq(File.join(Dir.pwd, "modelling_dataset.csv"))
      end

      it "keeps a relative root fixed when the working directory changes later" do
        Dir.mktmpdir do |parent|
          FileUtils.mkdir_p(File.join(parent, "app"))
          FileUtils.mkdir_p(File.join(parent, "elsewhere"))
          Dir.chdir(parent) do
            file = write_temp_yaml(base_config.deep_merge("training" => { "modelling_dataset_path" => "ltr.csv" }))
            Ltr.config.root = "app"
            loader = Ltr::ConfigLoader.new(base_config_path: file.path, validate: false)
            Dir.chdir("elsewhere") do
              expect(loader.modelling_dataset_path).to eq(File.join(File.realpath(parent), "app", "ltr.csv"))
            end
          end
        end
      end
    end

    it "returns nil from local_deploy_path when deploy.local_path is blank" do
      file = write_temp_yaml(base_config.merge("deploy" => { "local" => true, "local_path" => "" }))

      config = Ltr::ConfigLoader.new(base_config_path: file.path, validate: false)

      expect(config.local_deploy_path).to be_nil
    end
  end

  describe "override merging" do
    it "merges nested hashes key by key but replaces arrays whole" do
      override = write_temp_yaml(
        "model" => { "hyperparameters" => { "max_depth" => 3 } },
        "search_time_features" => ["only_feature"]
      )

      config = Ltr::ConfigLoader.new(base_config_path: base_file.path, override_config_path: override.path)

      expect(config.hyperparameters).to eq("learning_rate" => 0.1, "max_depth" => 3)
      expect(config.search_time_features).to eq(["only_feature"])
    end

    it "keeps the base list when an override key has no value" do
      override = write_temp_yaml("search_time_features" => nil)
      config = Ltr::ConfigLoader.new(base_config_path: base_file.path, override_config_path: override.path)

      expect(config.search_time_features).to eq(["feature1", "feature2"])
    end

    it "keeps a non-empty base feature_engineering list when an override key has no value" do
      base = write_temp_yaml(base_config.merge("feature_engineering" => %w[rank relative_score]))
      override = write_temp_yaml("feature_engineering" => nil)
      config = Ltr::ConfigLoader.new(base_config_path: base.path, override_config_path: override.path)

      expect(config.feature_engineering).to eq(%w[rank relative_score])
    end

    it "clears the base list when an override sets it to an empty array" do
      override = write_temp_yaml("search_time_features" => [])
      config = Ltr::ConfigLoader.new(base_config_path: base_file.path, override_config_path: override.path, validate: false)

      expect(config.search_time_features).to eq([])
    end
  end

  describe "reload!" do
    it "reloads config" do
      config = Ltr::ConfigLoader.new(base_config_path: base_file.path)

      updated = base_config.merge("model" => { "name" => "new_model" })
      base_file.rewind
      base_file.write(updated.to_yaml)
      base_file.flush
      base_file.truncate(base_file.pos)

      config.reload!
      expect(config.model_name).to eq("new_model")
    end

    it "raises when the override file was deleted after the loader was built" do
      override = write_temp_yaml(override_config)
      config = Ltr::ConfigLoader.new(base_config_path: base_file.path, override_config_path: override.path)
      override.close
      override.unlink

      expect { config.reload! }
        .to raise_error(Ltr::ConfigurationError, /Failed to load configuration from .*No such file or directory/)
    end
  end

  describe "reload! after a failed load" do
    it "keeps the config and the pending changes when the override file was deleted" do
      override = write_temp_yaml(override_config)
      config = Ltr::ConfigLoader.new(base_config_path: base_file.path, override_config_path: override.path)
      config.hyperparameters = { "max_depth" => 9 }
      before_config = config.config.deep_dup
      override.close
      override.unlink

      expect { config.reload! }.to raise_error(Ltr::ConfigurationError)
      expect(config.config).to eq(before_config)
      expect(config.instance_variable_get(:@changed_paths)).to eq([%w[model hyperparameters]])
    end

    [
      ["an invalid config value", { "deploy" => { "local" => true, "local_path" => "" } }, Ltr::ConfigurationError, /deploy\.local_path/],
      ["an unknown feature engineering method", { "feature_engineering" => ["percentile"] }, ArgumentError, /percentile/],
    ].each do |description, bad_override, error_class, message|
      it "keeps the config and the pending changes when the override file holds #{description}" do
        override = write_temp_yaml(override_config)
        config = Ltr::ConfigLoader.new(base_config_path: base_file.path, override_config_path: override.path)
        config.hyperparameters = { "max_depth" => 9 }
        before_config = config.config.deep_dup
        override.rewind
        override.write(override_config.merge(bad_override).to_yaml)
        override.flush
        override.truncate(override.pos)

        expect { config.reload! }.to raise_error(error_class, message)
        expect(config.config).to eq(before_config)
        expect(config.instance_variable_get(:@changed_paths)).to eq([%w[model hyperparameters]])
      end
    end
  end

  describe "new" do
    it "requires base_config_path" do
      expect { described_class.new }.to raise_error(ArgumentError, /base_config_path/)
    end
  end

  describe "error handling" do
    it "raises if base config file does not exist" do
      expect {
        Ltr::ConfigLoader.new(base_config_path: "/nonexistent/path.yml")
      }.to raise_error(
        Ltr::ConfigurationError,
        %r{\AFailed to load configuration from /nonexistent/path.yml: No such file or directory}
      )
    end

    it "raises if override config file does not exist" do
      expect {
        Ltr::ConfigLoader.new(
          base_config_path: base_file.path,
          override_config_path: "/nonexistent/override.yml"
        )
      }.to raise_error(
        Ltr::ConfigurationError,
        %r{Failed to load configuration from /nonexistent/override.yml: No such file or directory}
      )
    end

    it "raises if YAML syntax is invalid" do
      invalid_file = Tempfile.new("bad.yml")
      invalid_file.write(":\nthis is not valid YAML")
      invalid_file.rewind

      expect {
        Ltr::ConfigLoader.new(base_config_path: invalid_file.path)
      }.to raise_error(Ltr::ConfigurationError, /Failed to load configuration from .*did not find expected key/)

      invalid_file.close
      invalid_file.unlink
    end
  end

  describe "feature_store_features=" do
    it "updates the feature store features in the config" do
      config = Ltr::ConfigLoader.new(base_config_path: base_file.path)
      new_features = ["new_feature3", "new_feature4"]

      config.feature_store_features = new_features

      expect(config.feature_store_features).to eq(new_features)
    end
  end

  describe "hyperparameters=" do
    it "updates the hyperparameters in the config" do
      config = Ltr::ConfigLoader.new(base_config_path: base_file.path)
      new_hyperparameters = { "learning_rate" => 0.05, "max_depth" => 5 }

      config.hyperparameters = new_hyperparameters

      expect(config.hyperparameters).to eq(new_hyperparameters)
    end
  end

  describe "hyperparameters= with symbol keys" do
    it "stores string keys so save! writes a file that loads again" do
      config = Ltr::ConfigLoader.new(base_config_path: base_file.path)

      config.hyperparameters = { max_depth: 9, learning_rate: 0.05 }
      config.save!

      expect(config.hyperparameters).to eq("max_depth" => 9, "learning_rate" => 0.05)
      reloaded = Ltr::ConfigLoader.new(base_config_path: base_file.path)
      expect(reloaded.hyperparameters).to eq("max_depth" => 9, "learning_rate" => 0.05)
    end
  end

  describe "hyperparameters= with nil" do
    it "leaves hyperparameters empty" do
      config = Ltr::ConfigLoader.new(base_config_path: base_file.path)

      config.hyperparameters = nil

      expect(config.hyperparameters).to eq({})
    end
  end

  describe "save! with a hyperparameter value set to nil or false" do
    before do
      write_file("nil_base.yml", "model:\n  name: m\n  hyperparameters:\n    early_stopping_rounds: 10\n    max_depth: 6\n")
      write_file("nil_override.yml", "model:\n  name: m\n")
    end

    let(:loader) do
      Ltr::ConfigLoader.new(base_config_path: "nil_base.yml", override_config_path: "nil_override.yml", validate: false)
    end

    it "raises for a nil value, names the key path, and leaves the override file unchanged" do
      loader.hyperparameters = loader.hyperparameters.merge("early_stopping_rounds" => nil)

      expect { loader.save! }.to raise_error(ArgumentError, /model\.hyperparameters\.early_stopping_rounds/)
      expect(File.read("nil_override.yml")).to eq("model:\n  name: m\n")
    end

    it "saves false and loads it back as false" do
      loader.hyperparameters = loader.hyperparameters.merge("early_stopping_rounds" => false)
      loader.save!

      reloaded = Ltr::ConfigLoader.new(base_config_path: "nil_base.yml", override_config_path: "nil_override.yml", validate: false)
      expect(reloaded.hyperparameters["early_stopping_rounds"]).to be(false)
    end
  end

  describe "save!" do
    it "saves the current config to the base config path" do
      config = Ltr::ConfigLoader.new(base_config_path: base_file.path)
      original_features = config.search_time_features
      new_features = ["saved_feature1", "saved_feature2"]

      config.search_time_features = new_features
      config.save!

      reloaded_config = Ltr::ConfigLoader.new(base_config_path: base_file.path)
      expect(reloaded_config.search_time_features).to eq(new_features)
      expect(reloaded_config.search_time_features).not_to eq(original_features)
    end

    it "saves optimized_features so a reloaded config returns the list" do
      config = Ltr::ConfigLoader.new(base_config_path: base_file.path)

      config.optimized_features = %w[feature1 feature3]
      config.save!

      expect(Ltr::ConfigLoader.new(base_config_path: base_file.path).optimized_features).to eq(%w[feature1 feature3])
    end

    it "saves to override config path when present" do
      config = Ltr::ConfigLoader.new(
        base_config_path: base_file.path,
        override_config_path: override_file.path
      )
      new_features = ["override_feature1", "override_feature2"]

      config.search_time_features = new_features
      config.save!

      override_content = YAML.load_file(override_file.path)
      expect(override_content["search_time_features"]).to eq(new_features)
    end

    context "when the config files read secrets with ERB" do
      let(:erb_base_path) do
        write_file("erb_base.yml", <<~YAML)
          model:
            name: test_model
            hyperparameters:
              learning_rate: 0.1
          search_time_features:
            - feature1
          ubi_data_loader:
            opensearch:
              password: <%= ENV["LTR_TEST_PASSWORD"] %>
        YAML
        "erb_base.yml"
      end
      let(:erb_override_path) do
        write_file("erb_override.yml", "model:\n  name: overridden_model\n")
        "erb_override.yml"
      end

      around do |example|
        ENV["LTR_TEST_PASSWORD"] = "s3cret"
        example.run
      ensure
        ENV.delete("LTR_TEST_PASSWORD")
      end

      it "writes only the changed keys to the override file" do
        config = Ltr::ConfigLoader.new(base_config_path: erb_base_path, override_config_path: erb_override_path)

        config.search_time_features = ["new_feature"]
        config.save!

        expect(YAML.load_file(erb_override_path)).to eq(
          "model" => { "name" => "overridden_model" },
          "search_time_features" => ["new_feature"]
        )
        expect(File.read(erb_override_path)).not_to include("s3cret")
      end

      it "keeps the ERB tags in the base file" do
        config = Ltr::ConfigLoader.new(base_config_path: erb_base_path)

        config.hyperparameters = { max_depth: 9 }
        config.save!

        expect(File.read(erb_base_path)).to include('<%= ENV["LTR_TEST_PASSWORD"] %>')
        expect(File.read(erb_base_path)).not_to include("s3cret")
        expect(Ltr::ConfigLoader.new(base_config_path: erb_base_path).hyperparameters).to eq("max_depth" => 9)
      end

      it "keeps single-quoted ERB tags unquoted, so untouched keys keep their type" do
        write_file("quoted_base.yml", <<~YAML)
          model:
            name: test_model
          search_time_features:
            - feature1
          training:
            nthread: <%= Integer(ENV.fetch('LTR_NTHREAD', 4)) %>
          deploy:
            local: <%= ENV['LTR_LOCAL'] == '1' %>
        YAML
        config = Ltr::ConfigLoader.new(base_config_path: "quoted_base.yml", validate: false)

        config.search_time_features = ["new_feature"]
        config.save!

        expect(File.read("quoted_base.yml")).to include(
          "nthread: <%= Integer(ENV.fetch('LTR_NTHREAD', 4)) %>",
          "local: <%= ENV['LTR_LOCAL'] == '1' %>"
        )
        reloaded = Ltr::ConfigLoader.new(base_config_path: "quoted_base.yml", validate: false)
        expect(reloaded.nthread).to eq(4)
        expect(reloaded.deploy["local"]).to be(false)
      end

      it "saves a file whose ERB is not valid YAML on its own" do
        write_file("block_base.yml", <<~YAML)
          model:
            name: test_model
          search_time_features:
            - feature1
          <% if ENV["LTR_TEST_PASSWORD"] %>
          deploy:
            local: true
          <% end %>
          x: <%= ENV.fetch("LTR_TEST_A", "a #b") %>
        YAML
        config = Ltr::ConfigLoader.new(base_config_path: "block_base.yml", validate: false)

        config.search_time_features = ["new_feature"]
        config.save!

        expect(File.read("block_base.yml")).to include(
          "<% if ENV[\"LTR_TEST_PASSWORD\"] %>", "<% end %>", 'x: <%= ENV.fetch("LTR_TEST_A", "a #b") %>'
        )
        expect(Ltr::ConfigLoader.new(base_config_path: "block_base.yml", validate: false).search_time_features)
          .to eq(["new_feature"])
      end

      it "adds a nested key under a parent the file already has, and the parent when it is missing" do
        write_file("parent_override.yml", "model:\n  name: overridden_model\n")
        write_file("no_parent_override.yml", "name: bare\n")

        with_parent = Ltr::ConfigLoader.new(base_config_path: erb_base_path, override_config_path: "parent_override.yml")
        without_parent = Ltr::ConfigLoader.new(base_config_path: erb_base_path, override_config_path: "no_parent_override.yml")
        [with_parent, without_parent].each do |config|
          config.hyperparameters = { max_depth: 9 }
          config.save!
        end

        expect(YAML.load_file("parent_override.yml")).to eq(
          "model" => { "name" => "overridden_model", "hyperparameters" => { "max_depth" => 9 } }
        )
        expect(YAML.load_file("no_parent_override.yml")).to eq(
          "name" => "bare", "model" => { "hyperparameters" => { "max_depth" => 9 } }
        )
      end

      it "drops a pending change on reload!, so save! does not write the base values to the override file" do
        config = Ltr::ConfigLoader.new(base_config_path: erb_base_path, override_config_path: erb_override_path)

        config.hyperparameters = { max_depth: 9 }
        config.reload!
        config.save!

        expect(YAML.load_file(erb_override_path)).to eq("model" => { "name" => "overridden_model" })
        expect(File.read(erb_override_path)).not_to include("s3cret")
      end

      it "writes a key changed twice once" do
        config = Ltr::ConfigLoader.new(base_config_path: erb_base_path, override_config_path: erb_override_path)

        config.search_time_features = ["first"]
        config.search_time_features = ["second"]
        config.save!

        expect(File.read(erb_override_path).scan("search_time_features:").size).to eq(1)
        expect(YAML.load_file(erb_override_path)["search_time_features"]).to eq(["second"])
      end

      it "does not touch the file when nothing changed" do
        File.write(erb_override_path, "model:\n  name: overridden_model\n\n\n")
        config = Ltr::ConfigLoader.new(base_config_path: erb_base_path, override_config_path: erb_override_path)

        config.save!

        expect(File.read(erb_override_path)).to eq("model:\n  name: overridden_model\n\n\n")
      end

      it "replaces an existing one-line empty list instead of adding a second key" do
        File.write(erb_override_path, "model:\n  name: overridden_model\nsearch_time_features: []\n")
        config = Ltr::ConfigLoader.new(base_config_path: erb_base_path, override_config_path: erb_override_path)

        config.search_time_features = ["z"]
        config.save!

        expect(File.read(erb_override_path).scan("search_time_features:").size).to eq(1)
        expect(YAML.load_file(erb_override_path)["search_time_features"]).to eq(["z"])
      end

      it "saves an empty and a nil list so they load back as empty lists" do
        config = Ltr::ConfigLoader.new(base_config_path: erb_base_path, override_config_path: erb_override_path)
        config.search_time_features = nil
        config.save!
        config.search_time_features = []
        config.save!

        expect(File.read(erb_override_path)).to include("search_time_features: []\n")
        expect(Ltr::ConfigLoader.new(base_config_path: erb_base_path, override_config_path: erb_override_path).search_time_features).to eq([])
      end
    end
  end

  describe "feature_engineering" do
    it "returns empty array when not configured" do
      config = Ltr::ConfigLoader.new(base_config_path: base_file.path)

      expect(config.feature_engineering).to eq([])
    end

    it "raises on unknown engineering methods during reload" do
      config_with_bad_method = base_config.merge("feature_engineering" => %w[rank percentile])
      file = write_temp_yaml(config_with_bad_method)

      expect {
        Ltr::ConfigLoader.new(base_config_path: file.path)
      }.to raise_error(ArgumentError, /Unknown feature engineering method: percentile/)
    end
  end

  describe "dataset_aggregation" do
    it "returns empty hash when not configured" do
      config = Ltr::ConfigLoader.new(base_config_path: base_file.path)

      expect(config.dataset_aggregation).to eq({})
    end

    it "returns the configured block" do
      config_with_aggregation = base_config.merge(
        "dataset_aggregation" => { "staging_root" => "tmp/staging", "sqlite" => { "cache_size_mb" => 512 } }
      )
      file = write_temp_yaml(config_with_aggregation)
      config = Ltr::ConfigLoader.new(base_config_path: file.path)

      expect(config.dataset_aggregation).to eq({ "staging_root" => "tmp/staging", "sqlite" => { "cache_size_mb" => 512 } })
    end
  end

  describe "unquoted YAML dates" do
    it "loads a date value" do
      write_file("dates.yml", "name: dated\nmodel:\n  name: m\nubi_data_loader:\n  start: 2024-01-01\n")
      config = Ltr::ConfigLoader.new(base_config_path: "dates.yml", validate: false)

      expect(config.ubi_data_loader["start"]).to eq(Date.new(2024, 1, 1))
    end

    it "loads a timestamp value as a UTC time" do
      write_file("dates.yml", "name: dated\nmodel:\n  name: m\nubi_data_loader:\n  at: 2024-01-01 10:00:00\n")
      config = Ltr::ConfigLoader.new(base_config_path: "dates.yml", validate: false)

      expect(config.ubi_data_loader["at"]).to eq(Time.utc(2024, 1, 1, 10))
    end

    it "wraps an error in an ERB tag" do
      write_file("erb.yml", "name: <%= ENV[ %>\nmodel:\n  name: m\n")

      expect { Ltr::ConfigLoader.new(base_config_path: "erb.yml", validate: false) }
        .to raise_error(Ltr::ConfigurationError, /Failed to load configuration from .*erb.yml/)
    end

    it "raises when the top level is not a mapping" do
      write_file("list.yml", "- one\n- two\n")

      expect { Ltr::ConfigLoader.new(base_config_path: "list.yml", validate: false) }
        .to raise_error(Ltr::ConfigurationError, /list.yml.*mapping/)
    end

    it "still rejects other classes" do
      write_file("object.yml", "name: bad\nmodel:\n  name: m\nubi_data_loader:\n  loader: !ruby/object:OpenStruct {}\n")

      expect { Ltr::ConfigLoader.new(base_config_path: "object.yml", validate: false) }
        .to raise_error(Ltr::ConfigurationError, /Failed to load configuration/)
    end
  end

  describe "a section key with no children" do
    it "reads as an empty hash or array and does not raise" do
      file = write_temp_yaml(base_config.merge("deploy" => nil, "ssm" => nil, "training" => nil, "feature_engineering" => nil))
      config = Ltr::ConfigLoader.new(base_config_path: file.path, validate: false)

      expect(config.deploy).to eq({})
      expect(config.ssm).to eq({})
      expect(config.training).to eq({})
      expect(config.feature_engineering).to eq([])
      expect(config.local_deploy_enabled?).to be(false)
    end

    it "keeps the base section when an override file leaves it blank" do
      local_deploy = { "local" => true, "local_path" => "model.ubj", "metric" => "ndcg", "minimum_metric_value" => 0.5 }
      local_base = write_temp_yaml(base_config.merge("deploy" => local_deploy))
      blank_override = write_temp_yaml("deploy" => nil)
      config = Ltr::ConfigLoader.new(base_config_path: local_base.path, override_config_path: blank_override.path)

      expect(config.deploy).to eq(local_deploy)
      expect(config.local_deploy_enabled?).to be(true)
    end

    it "keeps the base scalar when an override leaves it blank" do
      blank_override = write_temp_yaml("deploy" => { "local_path" => nil })
      config = Ltr::ConfigLoader.new(base_config_path: base_file.path, override_config_path: blank_override.path)

      expect(config.deploy).to eq({ "local" => false, "local_path" => "model.ubj" })
    end
  end

  describe "label_transformer_settings" do
    it "returns the whole label_transformer block" do
      config_with_groups = base_config.merge(
        "label_transformer" => { "class" => "Ltr::DatasetAggregation::PerQueryKMeansLabelTransformer", "groups" => 10 }
      )
      file = write_temp_yaml(config_with_groups)
      config = Ltr::ConfigLoader.new(base_config_path: file.path)

      expect(config.label_transformer_settings).to eq(
        "class" => "Ltr::DatasetAggregation::PerQueryKMeansLabelTransformer", "groups" => 10
      )
    end

    it "returns an empty hash when the block is absent" do
      file = write_temp_yaml(base_config.except("label_transformer"))
      config = Ltr::ConfigLoader.new(base_config_path: file.path)

      expect(config.label_transformer_settings).to eq({})
    end
  end

  describe "hit_ids_field" do
    it "defaults to query_response_hit_ids" do
      file = write_temp_yaml(base_config.merge("dataset_builder" => {}))
      config = Ltr::ConfigLoader.new(base_config_path: file.path)

      expect(config.hit_ids_field).to eq("query_response_hit_ids")
    end

    it "returns the configured dataset_builder.hit_ids_field" do
      file = write_temp_yaml(base_config.merge("dataset_builder" => { "hit_ids_field" => "shown_ids" }))
      config = Ltr::ConfigLoader.new(base_config_path: file.path)

      expect(config.hit_ids_field).to eq("shown_ids")
    end
  end

  describe "seed" do
    def load_config(overrides)
      file = write_temp_yaml(base_config.merge(overrides))
      Ltr::ConfigLoader.new(base_config_path: file.path)
    end

    it "defaults to 1967" do
      expect(load_config({}).seed).to eq(1967)
    end

    it "defaults to 1967 for `seed: ~` when validation is off" do
      file = write_temp_yaml(base_config.merge("seed" => nil))
      config = Ltr::ConfigLoader.new(base_config_path: file.path, validate: false)

      expect(config.seed).to eq(1967)
    end

    it "returns the top-level seed" do
      expect(load_config("seed" => 42).seed).to eq(42)
    end

    it "gives every reader the top-level seed and ignores the old keys" do
      config = load_config(
        "seed" => 42,
        "optimization" => { "metric_to_optimize" => "ndcg", "random_seed" => 5 },
        "dataset_builder" => { "random_seed" => 6 }
      )

      expect(config.seed).to eq(42)
      expect(Ltr::DatasetAggregation::DatasetBuilder::Context.build(config).random_seed).to eq(42)
    end

    [nil, "1967", 1.5, "abc"].each do |value|
      it "raises at load for seed #{value.inspect}" do
        expect { load_config("seed" => value) }
          .to raise_error(Ltr::ConfigurationError, /seed must be an integer/)
      end
    end

    it "raises for a bad seed when there is no optimization section" do
      config = base_config.except("optimization").merge("seed" => "abc")
      file = write_temp_yaml(config)

      expect { Ltr::ConfigLoader.new(base_config_path: file.path) }
        .to raise_error(Ltr::ConfigurationError, /seed must be an integer/)
    end

    it "loads when optimization.random_seed is nil" do
      expect { load_config("optimization" => { "metric_to_optimize" => "ndcg", "random_seed" => nil }) }.not_to raise_error
    end
  end

  describe "query_id_field" do
    it "defaults to query_id" do
      file = write_temp_yaml(base_config.merge("dataset_builder" => {}))

      expect(Ltr::ConfigLoader.new(base_config_path: file.path).query_id_field).to eq("query_id")
    end

    it "returns the configured dataset_builder.query_id_field" do
      file = write_temp_yaml(base_config.merge("dataset_builder" => { "query_id_field" => "qid" }))

      expect(Ltr::ConfigLoader.new(base_config_path: file.path).query_id_field).to eq("qid")
    end
  end

  describe "doc_id_field" do
    it "defaults to doc_id" do
      file = write_temp_yaml(base_config.merge("dataset_builder" => {}))

      expect(Ltr::ConfigLoader.new(base_config_path: file.path).doc_id_field).to eq("doc_id")
    end

    it "returns the configured dataset_builder.doc_id_field" do
      file = write_temp_yaml(base_config.merge("dataset_builder" => { "doc_id_field" => "product_id" }))

      expect(Ltr::ConfigLoader.new(base_config_path: file.path).doc_id_field).to eq("product_id")
    end
  end

  describe "split roles" do
    it "defaults early stopping and evaluation to test, and the optimization objective to val" do
      config = Ltr::ConfigLoader.new(base_config_path: base_file.path)

      expect(config.early_stopping_split).to eq("test")
      expect(config.evaluation_split).to eq("test")
      expect(config.optimization_split).to eq("val")
    end

    it "returns the configured split for each role" do
      file = write_temp_yaml(
        base_config.merge(
          "training" => base_config["training"].merge("early_stopping_split" => "test"),
          "evaluation" => base_config["evaluation"].merge("split" => "val"),
          "optimization" => base_config["optimization"].merge("split" => "test")
        )
      )
      config = Ltr::ConfigLoader.new(base_config_path: file.path)

      expect(config.early_stopping_split).to eq("test")
      expect(config.evaluation_split).to eq("val")
      expect(config.optimization_split).to eq("test")
    end
  end

  describe "feature_transformations" do
    it "returns empty hash when not configured" do
      config = Ltr::ConfigLoader.new(base_config_path: base_file.path)

      expect(config.feature_transformations).to eq({})
    end

    it "returns configured transformations" do
      config_with_transforms = base_config.merge(
        "feature_transformations" => { "log1p" => %w[view_count purchase_count] }
      )
      file = write_temp_yaml(config_with_transforms)
      config = Ltr::ConfigLoader.new(base_config_path: file.path)

      expect(config.feature_transformations).to eq({ "log1p" => %w[view_count purchase_count] })
    end
  end

  describe "all_features with feature_engineering" do
    it "auto-expands BM25 features with derived names" do
      config_with_engineering = base_config.merge(
        "search_time_features" => %w[bm25_name bm25_brand cosine_similarity],
        "feature_engineering" => %w[rank relative_score]
      )
      file = write_temp_yaml(config_with_engineering)
      config = Ltr::ConfigLoader.new(base_config_path: file.path)

      expect(config.all_features).to contain_exactly(
        "bm25_name", "bm25_brand", "cosine_similarity",
        "bm25_name_rank", "bm25_name_relative_score",
        "bm25_brand_rank", "bm25_brand_relative_score",
        "feature3", "feature4"
      )
    end

    it "lists a feature once when it is both search-time and feature-store backed" do
      overlapping_config = base_config.merge(
        "search_time_features" => %w[feature1 view_count],
        "feature_store" => base_config["feature_store"].merge("features" => %w[view_count purchase_count])
      )
      file = write_temp_yaml(overlapping_config)
      config = Ltr::ConfigLoader.new(base_config_path: file.path)

      expect(config.all_features).to eq(%w[feature1 view_count purchase_count])
    end
  end

  describe "all_features with optimized_features" do
    it "returns the optimized list as is, without deriving names again" do
      optimized_config = base_config.merge(
        "search_time_features" => %w[bm25_name bm25_name_rank],
        "feature_engineering" => %w[rank relative_score],
        "optimized_features" => %w[bm25_name bm25_name_rank view_count]
      )
      file = write_temp_yaml(optimized_config)
      config = Ltr::ConfigLoader.new(base_config_path: file.path)

      expect(config.all_features).to eq(%w[bm25_name bm25_name_rank view_count])
    end
  end

  describe "an old key in an override file" do
    before { allow(Ltr.config.logger).to receive(:warn) }

    it "warns that training.shuffle is unknown and still loads" do
      override = write_temp_yaml("training" => { "shuffle" => true })

      Ltr::ConfigLoader.new(base_config_path: base_file.path, override_config_path: override.path)

      expect(Ltr.config.logger).to have_received(:warn).with(/Unknown config key `training\.shuffle`/)
    end
  end

  describe "label_transformer section checks" do
    let(:logger) { Ltr.config.logger }

    before { allow(logger).to receive(:warn) }

    it "warns about a misspelled key when the class is an absolute built-in name" do
      file = write_temp_yaml(base_config.merge(
        "label_transformer" => { "class" => "::Ltr::DatasetAggregation::PerQueryMinMaxLabelTransformer", "rangee" => [1, 32] }
      ))
      Ltr::ConfigLoader.new(base_config_path: file.path)

      expect(logger).to have_received(:warn).with(/label_transformer\.rangee/)
    end

    it "loads when label_transformer is not a hash" do
      file = write_temp_yaml(base_config.merge("label_transformer" => "wrong"))

      expect { Ltr::ConfigLoader.new(base_config_path: file.path) }.not_to raise_error
    end
  end

  describe "all_features with an empty optimized_features list" do
    it "falls back to the configured features" do
      file = write_temp_yaml(base_config.merge("optimized_features" => []))
      config = Ltr::ConfigLoader.new(base_config_path: file.path)

      expect(config.optimized_features).to be_nil
      expect(config.all_features).to contain_exactly("feature1", "feature2", "feature3", "feature4")
    end
  end

  describe "stale optimized_features warning" do
    let(:logger) { Ltr.config.logger }

    before { allow(logger).to receive(:warn) }

    it "stays quiet when the list matches the configured features in any order" do
      file = write_temp_yaml(base_config.merge("optimized_features" => %w[feature4 feature3 feature2 feature1]))
      Ltr::ConfigLoader.new(base_config_path: file.path)

      expect(logger).not_to have_received(:warn)
    end

    it "stays quiet when optimized_features is not set" do
      file = write_temp_yaml(base_config)
      Ltr::ConfigLoader.new(base_config_path: file.path)

      expect(logger).not_to have_received(:warn)
    end

    it "warns when a feature was added to the config after optimize" do
      file = write_temp_yaml(base_config.merge(
        "search_time_features" => %w[feature1 feature2 feature5],
        "optimized_features" => %w[feature1 feature2 feature3 feature4]
      ))
      Ltr::ConfigLoader.new(base_config_path: file.path)

      expect(logger).to have_received(:warn).once.with(/Re-run `ltr:optimize`\.\z/)
    end

    it "stays quiet when SSM is on, because training reads the features from SSM" do
      file = write_temp_yaml(base_config.merge(
        "ssm" => { "enabled" => true },
        "optimized_features" => %w[feature1 feature2 feature3 feature4 feature5]
      ))
      Ltr::ConfigLoader.new(base_config_path: file.path, validate: false)

      expect(logger).not_to have_received(:warn)
    end

    it "warns when a feature was removed from the config after optimize" do
      file = write_temp_yaml(base_config.merge("optimized_features" => %w[feature1 feature2 feature3 feature4 feature5]))
      Ltr::ConfigLoader.new(base_config_path: file.path)

      expect(logger).to have_received(:warn).once.with(/Re-run `ltr:optimize`\.\z/)
    end
  end

  describe "example config" do
    around do |example|
      originals = %w[SAGEMAKER_EXECUTION_ROLE SAGEMAKER_BUCKET].to_h { |name| [name, ENV.delete(name)] }
      example.run
    ensure
      originals.each { |name, value| value ? ENV[name] = value : ENV.delete(name) }
    end

    let(:example_config_path) { File.expand_path("../../lib/ltr/configuration/example_config.yml", __dir__) }

    def default_loader_with_override(deploy)
      file = write_temp_yaml("deploy" => deploy)
      Ltr::ConfigLoader.new(base_config_path: example_config_path, override_config_path: file.path)
    end

    let(:deploy_settings) do
      { "enabled" => true, "metric" => "ndcg", "minimum_metric_value" => 0.5, "sagemaker_bucket" => "some-bucket" }
    end

    it "sets the seed at the top and nowhere else" do
      example = YAML.safe_load(ERB.new(File.read(example_config_path)).result)

      expect(example["seed"]).to eq(1967)
      expect(example["optimization"]).not_to have_key("random_seed")
      expect(example["dataset_builder"]).not_to have_key("random_seed")
      expect(example["model"]["hyperparameters"]).not_to have_key("seed")
    end

    it "loads and validates with no override file" do
      loader = Ltr::ConfigLoader.new(base_config_path: example_config_path)

      expect(loader.model_name).to eq("ltr-model")
      expect(loader.deploy).to include("enabled" => false, "sagemaker_bucket" => nil, "execution_role" => nil)
    end

    it "ships a complexity_penalty of 0.0001 so quality, not the min_features floor, picks the feature set" do
      loader = Ltr::ConfigLoader.new(base_config_path: example_config_path)

      expect(loader.optimization.fetch("complexity_penalty")).to eq(0.0001)
    end

    it "reads SAGEMAKER_BUCKET through ERB" do
      ENV["SAGEMAKER_BUCKET"] = "bucket-from-env"

      loader = default_loader_with_override(deploy_settings.except("sagemaker_bucket").merge("execution_role" => "arn:aws:iam::123456789012:role/configured"))

      expect(loader.deploy["sagemaker_bucket"]).to eq("bucket-from-env")
    end

    it "lets a host override win over SAGEMAKER_BUCKET" do
      ENV["SAGEMAKER_BUCKET"] = "bucket-from-env"

      loader = default_loader_with_override(deploy_settings.merge("execution_role" => "arn:aws:iam::123456789012:role/configured"))

      expect(loader.deploy["sagemaker_bucket"]).to eq("some-bucket")
    end

    it "fails validation when deploy is enabled and no bucket is set" do
      expect { default_loader_with_override(deploy_settings.except("sagemaker_bucket").merge("execution_role" => "arn:aws:iam::123456789012:role/configured")) }
        .to raise_error(Ltr::ConfigurationError, /deploy\.sagemaker_bucket is required/)
    end

    it "reads SAGEMAKER_EXECUTION_ROLE through ERB" do
      ENV["SAGEMAKER_EXECUTION_ROLE"] = "arn:aws:iam::123456789012:role/from-env"

      loader = default_loader_with_override(deploy_settings)

      expect(loader.deploy["execution_role"]).to eq("arn:aws:iam::123456789012:role/from-env")
    end

    it "lets a host override win over SAGEMAKER_EXECUTION_ROLE" do
      ENV["SAGEMAKER_EXECUTION_ROLE"] = "arn:aws:iam::123456789012:role/from-env"

      loader = default_loader_with_override(deploy_settings.merge("execution_role" => "arn:aws:iam::123456789012:role/configured"))

      expect(loader.deploy["execution_role"]).to eq("arn:aws:iam::123456789012:role/configured")
    end

    it "fails validation when deploy is enabled and neither is set" do
      expect { default_loader_with_override(deploy_settings) }
        .to raise_error(Ltr::ConfigurationError, /deploy\.execution_role is required/)
    end
  end

  describe "#metric_to_optimize" do
    it "returns the metric in lowercase" do
      file = write_temp_yaml(base_config.merge("optimization" => { "metric_to_optimize" => "NDCG@5" }))

      expect(Ltr::ConfigLoader.new(base_config_path: file.path).metric_to_optimize).to eq("ndcg@5")
    end
  end

  describe "validation" do
    it "raises when deploy metric is not in evaluation metrics" do
      invalid_config = base_config.merge(
        "deploy" => {
          "enabled" => true,
          "metric" => "mrr",
          "minimum_metric_value" => 0.5,
          "execution_role" => "arn:aws:iam::123456789012:role/r",
          "sagemaker_bucket" => "some-bucket",
        }
      )
      file = write_temp_yaml(invalid_config)

      expect {
        Ltr::ConfigLoader.new(base_config_path: file.path)
      }.to raise_error(Ltr::ConfigurationError, /deploy\.metric 'mrr' must be listed/)
    end

    it "can skip validation when validate is false" do
      invalid_config = base_config.merge(
        "deploy" => { "enabled" => true, "metric" => "mrr", "minimum_metric_value" => 0.5 }
      )
      file = write_temp_yaml(invalid_config)

      expect {
        Ltr::ConfigLoader.new(base_config_path: file.path, validate: false)
      }.not_to raise_error
    end
  end

  describe "ssm_enabled?" do
    def loader_with_ssm(ssm_section)
      file = write_temp_yaml(base_config.merge("ssm" => ssm_section))
      Ltr::ConfigLoader.new(base_config_path: file.path, validate: false)
    end

    it "is true when ssm.enabled is the boolean true" do
      expect(loader_with_ssm({ "enabled" => true }).ssm_enabled?).to be(true)
    end

    it "is false when ssm.enabled is the string true" do
      expect(loader_with_ssm({ "enabled" => "true" }).ssm_enabled?).to be(false)
    end

    it "is false when ssm.enabled is false" do
      expect(loader_with_ssm({ "enabled" => false }).ssm_enabled?).to be(false)
    end

    it "is false when ssm.enabled is missing" do
      expect(loader_with_ssm({}).ssm_enabled?).to be(false)
    end

    it "is false when the ssm section is empty" do
      expect(loader_with_ssm(nil).ssm_enabled?).to be(false)
    end

    it "is false when the ssm section is missing" do
      file = write_temp_yaml(base_config)

      expect(Ltr::ConfigLoader.new(base_config_path: file.path).ssm_enabled?).to be(false)
    end
  end

  describe "debug_mode?" do
    def loader_with_dataset_builder(section)
      file = write_temp_yaml(base_config.merge("dataset_builder" => section))
      Ltr::ConfigLoader.new(base_config_path: file.path, validate: false)
    end

    it "is true when dataset_builder.debug_mode is the boolean true" do
      expect(loader_with_dataset_builder({ "debug_mode" => true }).debug_mode?).to be(true)
    end

    it "is false when the dataset_builder section is missing" do
      file = write_temp_yaml(base_config)

      expect(Ltr::ConfigLoader.new(base_config_path: file.path, validate: false).debug_mode?).to be(false)
    end

    it "is false when dataset_builder.debug_mode is the string true" do
      expect(loader_with_dataset_builder({ "debug_mode" => "true" }).debug_mode?).to be(false)
    end
  end
end
