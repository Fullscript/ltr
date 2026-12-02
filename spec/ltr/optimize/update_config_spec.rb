# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Optimize::UpdateConfig do
  let(:tmp_dir) { Pathname.new(Dir.mktmpdir("ltr-update-config")) }
  let(:base_config_path) { tmp_dir.join("ltr_test_config.yml") }
  let(:all_sections) { described_class::PATTERNS.keys }
  let(:without_optimized_features) { all_sections - [described_class::OPTIMIZED_FEATURES] }
  let(:original_yaml_content) do
    <<~YAML
      # Main model configuration
      model:
        type: xgboost
        name: test-model
        # Hyperparameters for the model
        hyperparameters:
          eval_metric: ndcg@24
          learning_rate: 0.1
          max_depth: 6
          seed: 1967

      # Training configuration
      training:
        validation_split: 0.2

      # Feature list for training
      search_time_features:
        - relevancy
        - bm25_name
        - bm25_description

      # Feature store configuration
      feature_store:
        enabled: true
        features:
          - price
          - view_count

      # Evaluation settings
      evaluation:
        metrics:
          - ndcg
          - precision
    YAML
  end

  let(:updated_features) { %w[relevancy bm25_description bm25_combined] }
  let(:updated_feature_store_features) { %w[price purchase_count] }
  let(:updated_hyperparameters) do
    {
      "eval_metric" => "ndcg@24",
      "learning_rate" => 0.15,
      "max_depth" => 8,
      "seed" => 1967,
      "n_estimators" => 200,
    }
  end

  let(:config) do
    loader = Ltr::ConfigLoader.new(base_config_path: base_config_path.to_s, validate: false)
    loader.search_time_features = updated_features
    loader.feature_store_features = updated_feature_store_features
    loader.hyperparameters = updated_hyperparameters
    loader
  end

  before do
    File.write(base_config_path, original_yaml_content)
  end

  after { FileUtils.rm_rf(tmp_dir) }

  describe "#call" do
    it "requires paths" do
      expect { described_class.call(config) }.to raise_error(ArgumentError, /paths/)
    end

    context "when updating with base config path" do
      it "preserves YAML format while updating features, feature store features, and hyperparameters" do
        expected_content = <<~YAML
          # Main model configuration
          model:
            type: xgboost
            name: test-model
            # Hyperparameters for the model
            hyperparameters:
              eval_metric: ndcg@24
              learning_rate: 0.15
              max_depth: 8
              seed: 1967
              n_estimators: 200

          # Training configuration
          training:
            validation_split: 0.2

          # Feature list for training
          search_time_features:
            - relevancy
            - bm25_description
            - bm25_combined

          # Feature store configuration
          feature_store:
            enabled: true
            features:
              - price
              - purchase_count

          # Evaluation settings
          evaluation:
            metrics:
              - ndcg
              - precision
        YAML

        Ltr::Optimize::UpdateConfig.call(config, paths: without_optimized_features)

        updated_content = File.read(base_config_path)
        expect(updated_content.strip).to eq(expected_content.strip)
      end
    end

    context "when limited to some paths" do
      it "rewrites only those sections and leaves the others as they are" do
        described_class.call(config, paths: [described_class::SEARCH_TIME_FEATURES])

        written = File.read(base_config_path)
        expect(written).to include("  - bm25_combined")
        expect(written).to include("    - view_count")
        expect(written).to include("    learning_rate: 0.1")
      end
    end

    context "when adding missing sections" do
      let(:original_yaml_content) { "model:\n  name: m\nname: kept\n" }
      let(:config) do
        instance_double(
          Ltr::ConfigLoader,
          writable_config_path: base_config_path.to_s,
          search_time_features: updated_features,
          optimized_features: updated_features,
          feature_store_features: updated_feature_store_features,
          hyperparameters: updated_hyperparameters
        )
      end

      it "puts a nested key under its parent and a top-level key at the end" do
        described_class.call(
          config,
          paths: [described_class::HYPERPARAMETERS, described_class::SEARCH_TIME_FEATURES]
        )

        written = File.read(base_config_path)
        expect(written).to start_with("model:\n  hyperparameters:\n    eval_metric: ndcg@24\n")
        expect(written).to end_with("\nsearch_time_features:\n  - relevancy\n  - bm25_description\n  - bm25_combined\n")
        expect(written).to include("  name: m\nname: kept\n")
      end

      it "adds every missing section" do
        described_class.call(config, paths: all_sections)

        expect(YAML.load_file(base_config_path)).to include(
          "search_time_features" => updated_features,
          "optimized_features" => updated_features
        )
        expect(YAML.load_file(base_config_path).dig("feature_store", "features")).to eq(updated_feature_store_features)
        expect(YAML.load_file(base_config_path).dig("model", "hyperparameters")).to include("max_depth" => 8)
      end
    end

    context "when the config has optimized features" do
      let(:optimized_only) { { paths: [described_class::OPTIMIZED_FEATURES] } }

      before { config.optimized_features = %w[relevancy view_count] }

      it "adds the optimized_features section at the end when the file has none" do
        described_class.call(config, **optimized_only)

        expect(File.read(base_config_path)).to end_with(<<~YAML)
          evaluation:
            metrics:
              - ndcg
              - precision

          optimized_features:
            - relevancy
            - view_count
        YAML
      end

      it "adds the optimized_features section when the file lacks it" do
        described_class.call(config, paths: all_sections)

        expect(YAML.load_file(base_config_path)).to include("optimized_features" => %w[relevancy view_count])
      end

      it "replaces the optimized_features section when the file has one" do
        File.write(base_config_path, "#{original_yaml_content}\noptimized_features:\n  - old\n  - older\n")

        described_class.call(config, paths: all_sections)

        reloaded = Ltr::ConfigLoader.new(base_config_path: base_config_path.to_s, validate: false)
        expect(reloaded.optimized_features).to eq(%w[relevancy view_count])
      end

      it "replaces a flow style optimized_features list instead of adding a second key" do
        File.write(base_config_path, "#{original_yaml_content}\noptimized_features: [old, older]\n")

        described_class.call(config, **optimized_only)

        expect(File.read(base_config_path).scan(/^optimized_features:/).size).to eq(1)
        reloaded = Ltr::ConfigLoader.new(base_config_path: base_config_path.to_s, validate: false)
        expect(reloaded.optimized_features).to eq(%w[relevancy view_count])
      end

      it "writes an empty list as []" do
        config.optimized_features = []

        described_class.call(config, **optimized_only)

        expect(File.read(base_config_path)).to end_with("\noptimized_features: []\n")
      end

      it "writes names that look like numbers or booleans as strings, so they load again" do
        config.optimized_features = %w[0.5 true view_count]

        described_class.call(config, **optimized_only)

        reloaded = Ltr::ConfigLoader.new(base_config_path: base_config_path.to_s, validate: false)
        expect(reloaded.optimized_features).to eq(%w[0.5 true view_count])
      end
    end

    context "when a section has sibling keys after the replaced key" do
      let(:original_yaml_content) do
        <<~YAML
          model:
            hyperparameters:
              max_depth: 6
            trailing_key: kept

          search_time_features:
            - a

          feature_store:
            features:
              - b
            include_in_deployment: true
            # comment for the next key
            other: 1
        YAML
      end

      it "keeps the sibling keys and the comments after the replaced lists" do
        Ltr::Optimize::UpdateConfig.call(config, paths: without_optimized_features)

        expect(File.read(base_config_path)).to eq(
          <<~YAML
            model:
              hyperparameters:
                eval_metric: ndcg@24
                learning_rate: 0.15
                max_depth: 8
                seed: 1967
                n_estimators: 200

              trailing_key: kept

            search_time_features:
              - relevancy
              - bm25_description
              - bm25_combined

            feature_store:
              features:
                - price
                - purchase_count

              include_in_deployment: true
              # comment for the next key
              other: 1
          YAML
        )
      end
    end

    context "when the file has list items at the key's own indent, as Psych writes them" do
      let(:original_yaml_content) do
        <<~YAML
          search_time_features:
          - a
          feature_store:
            features:
            - b
            include_in_deployment: true
          model:
            hyperparameters:
              max_depth: 6
        YAML
      end

      it "replaces the column 0 list items so the file loads with the new values" do
        Ltr::Optimize::UpdateConfig.call(config, paths: all_sections)

        reloaded = Ltr::ConfigLoader.new(base_config_path: base_config_path.to_s, validate: false)
        expect(reloaded.search_time_features).to eq(updated_features)
        expect(reloaded.feature_store_features).to eq(updated_feature_store_features)
        expect(reloaded.config.dig("feature_store", "include_in_deployment")).to eq(true)
        expect(reloaded.hyperparameters).to eq(updated_hyperparameters)
      end
    end

    context "when a replaced section has comments and several blank lines" do
      let(:original_yaml_content) do
        <<~YAML
          search_time_features:
            - a
            # between items
            - b



          name: kept
          model:
            hyperparameters:
              max_depth: 6
          feature_store:
            features:
              - b
        YAML
      end

      it "moves the comments before the new list and collapses the blank lines to one" do
        Ltr::Optimize::UpdateConfig.call(config, paths: all_sections)

        expect(File.read(base_config_path)).to start_with(
          <<~YAML
            search_time_features:
              # between items
              - relevancy
              - bm25_description
              - bm25_combined

            name: kept
          YAML
        )
      end
    end

    context "when a comment sits between the lines of a replaced section" do
      def reload
        Ltr::ConfigLoader.new(base_config_path: base_config_path.to_s, validate: false)
      end

      let(:updated_hyperparameters) { { "max_depth" => 9, "eta" => 0.2 } }

      it "replaces the indented lines after a comment at the key's indent" do
        File.write(base_config_path, <<~YAML)
          search_time_features:
            - a
          model:
            hyperparameters:
              max_depth: 6
            # tuned below
              eta: 0.9
            name: m
          feature_store:
            features:
              - a
            # note
              - b
            path: x
        YAML

        Ltr::Optimize::UpdateConfig.call(config, paths: all_sections)

        reloaded = reload
        expect(reloaded.hyperparameters).to eq("max_depth" => 9, "eta" => 0.2)
        expect(reloaded.config.dig("model", "name")).to eq("m")
        expect(reloaded.feature_store_features).to eq(updated_feature_store_features)
        expect(reloaded.config.dig("feature_store", "path")).to eq("x")
        expect(File.read(base_config_path)).to include("# tuned below", "# note")
      end

      it "replaces list items at the key's indent that follow a comment" do
        File.write(base_config_path, <<~YAML)
          search_time_features:
          # - c
          - a
          # - d
          - b
          name: m
          model:
            hyperparameters:
              max_depth: 6
          feature_store:
            features:
            - a
            # - c
            - b
            include_in_deployment: true
        YAML

        Ltr::Optimize::UpdateConfig.call(config, paths: all_sections)

        reloaded = reload
        expect(reloaded.search_time_features).to eq(updated_features)
        expect(reloaded.feature_store_features).to eq(updated_feature_store_features)
        expect(reloaded.config["name"]).to eq("m")
        expect(reloaded.config.dig("feature_store", "include_in_deployment")).to eq(true)
      end

      it "leaves a comment in place when the line after it is not part of the section" do
        File.write(base_config_path, <<~YAML)
          search_time_features:
            - a
          model:
            hyperparameters:
              max_depth: 6
            # about name
            name: m
          feature_store:
            features:
              - a
        YAML

        Ltr::Optimize::UpdateConfig.call(config, paths: all_sections)

        expect(File.read(base_config_path)).to include("\n\n  # about name\n  name: m\n")
      end
    end

    context "when the section has comments and UpdateConfig runs twice" do
      let(:original_yaml_content) do
        <<~YAML
          search_time_features:
          # column zero
          # second in a row
            - a

            # after a blank
            - b
          model:
            hyperparameters:
              # tuned
              max_depth: 6
              # second
          feature_store:
            features:
              - b
          next: 1
        YAML
      end

      it "writes the same file on the second run" do
        Ltr::Optimize::UpdateConfig.call(config, paths: without_optimized_features)
        first_run = File.read(base_config_path)

        Ltr::Optimize::UpdateConfig.call(config, paths: without_optimized_features)

        expect(File.read(base_config_path)).to eq(first_run)
        expect(first_run).to include("search_time_features:\n# column zero\n# second in a row\n  # after a blank\n  - relevancy\n")
        expect(first_run).to include("  hyperparameters:\n    # tuned\n    eval_metric: ndcg@24\n")
      end
    end

    context "when a run of comments is long" do
      let(:original_yaml_content) do
        <<~YAML
          search_time_features:
            - a
          #{"  # note\n" * 5000}  - b
          model:
            hyperparameters:
              max_depth: 6
          feature_store:
            features:
              - b
        YAML
      end

      it "finishes quickly and keeps every comment" do
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

        Ltr::Optimize::UpdateConfig.call(config, paths: all_sections)

        expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 2
        content = File.read(base_config_path)
        expect(content.scan("  # note\n").size).to eq(5000)
        expect(content).not_to include("- a\n")
      end
    end

    context "when a list item is a lone dash" do
      let(:original_yaml_content) do
        <<~YAML
          search_time_features:
          - q
          -
            - t
          model:
            hyperparameters:
              max_depth: 6
          feature_store:
            features:
              - b
          next: 1
        YAML
      end

      it "replaces the item that has its value on the next line" do
        Ltr::Optimize::UpdateConfig.call(config, paths: all_sections)

        reloaded = Ltr::ConfigLoader.new(base_config_path: base_config_path.to_s, validate: false)
        expect(reloaded.search_time_features).to eq(updated_features)
      end
    end

    context "when a section is missing from the file" do
      let(:original_yaml_content) { "name: test\n" }
      let(:config) { Ltr::ConfigLoader.new(base_config_path: base_config_path.to_s, validate: false) }

      it "adds each section as an empty value" do
        Ltr::Optimize::UpdateConfig.call(config, paths: without_optimized_features)

        expect(YAML.load_file(base_config_path)).to eq(
          "name" => "test",
          "search_time_features" => [],
          "feature_store" => { "features" => [] },
          "model" => { "hyperparameters" => {} }
        )
      end
    end

    context "when hyperparameter values are not plain numbers" do
      let(:updated_hyperparameters) do
        {
          "objective" => "rank:ndcg",
          "eval_metric" => "ndcg@24 mrr",
          "verbose_eval" => false,
          "colsample_bytree" => 0.8,
        }
      end

      it "quotes strings with spaces and writes booleans and floats unquoted" do
        Ltr::Optimize::UpdateConfig.call(config, paths: all_sections)

        updated_content = File.read(base_config_path)
        expect(updated_content).to include(
          <<~YAML.gsub(/^/, "  ")
            hyperparameters:
              objective: rank:ndcg
              eval_metric: "ndcg@24 mrr"
              verbose_eval: false
              colsample_bytree: 0.8
          YAML
        )
      end
    end

    context "when a feature name would reload as another type" do
      let(:updated_features) { ["true", "*x", "0.5", "a: b"] }
      let(:updated_feature_store_features) { ["null", "#tag"] }

      it "quotes the names so they reload as the same strings" do
        Ltr::Optimize::UpdateConfig.call(config, paths: all_sections)

        reloaded = Ltr::ConfigLoader.new(base_config_path: base_config_path.to_s, validate: false)
        expect(reloaded.search_time_features).to eq(updated_features)
        expect(reloaded.feature_store_features).to eq(updated_feature_store_features)
      end
    end

    context "when a hyperparameter string would reload as another type" do
      let(:updated_hyperparameters) do
        { "flag" => "true", "ratio" => "0.5", "missing" => "null", "label" => 'say "hi" #now' }
      end

      it "quotes the strings so they reload as strings" do
        Ltr::Optimize::UpdateConfig.call(config, paths: all_sections)

        reloaded = Ltr::ConfigLoader.new(base_config_path: base_config_path.to_s, validate: false)
        expect(reloaded.hyperparameters).to eq(updated_hyperparameters)
      end
    end

    context "when a list is empty or nil" do
      let(:updated_features) { nil }
      let(:updated_feature_store_features) { [] }

      it "writes nil and [] as `key: []` that loads back as an empty list" do
        described_class.call(config, paths: all_sections)

        written = File.read(base_config_path)
        expect(written).to include("\nsearch_time_features: []\n")
        expect(written).to include("\n  features: []\n")
        expect(YAML.load_file(base_config_path)).to include("search_time_features" => [])
        expect(YAML.load_file(base_config_path).dig("feature_store", "features")).to eq([])
      end

      it "writes empty hyperparameters as `hyperparameters: {}`" do
        loader = Ltr::ConfigLoader.new(base_config_path: base_config_path.to_s, validate: false)
        loader.hyperparameters = {}
        described_class.call(loader, paths: [described_class::HYPERPARAMETERS])

        expect(YAML.load_file(base_config_path).dig("model", "hyperparameters")).to eq({})
      end
    end

    context "when the file has a one-line flow list" do
      let(:original_yaml_content) { "model:\n  name: m\nsearch_time_features: []\nfeature_store:\n  features: [a, b]\n" }

      it "replaces the one-line value and never adds a second key" do
        described_class.call(config, paths: all_sections)

        written = File.read(base_config_path)
        expect(written.scan("search_time_features:").size).to eq(1)
        expect(written.scan("  features:").size).to eq(1)
        expect(YAML.load_file(base_config_path)).to include("search_time_features" => updated_features)
        expect(YAML.load_file(base_config_path).dig("feature_store", "features")).to eq(updated_feature_store_features)
      end
    end

    context "when a parent key has a comment on its line" do
      let(:original_yaml_content) { "model:  # tuned\n  name: m\n" }
      let(:config) do
        loader = Ltr::ConfigLoader.new(base_config_path: base_config_path.to_s, validate: false)
        loader.hyperparameters = updated_hyperparameters
        loader
      end

      it "adds the nested key under the existing parent" do
        described_class.call(config, paths: [described_class::HYPERPARAMETERS])

        written = File.read(base_config_path)
        expect(written.scan(/^model:/).size).to eq(1)
        expect(YAML.load_file(base_config_path).dig("model", "name")).to eq("m")
        expect(YAML.load_file(base_config_path).dig("model", "hyperparameters")).to include("max_depth" => 8)
      end
    end

    context "when the parent key has a value on its line" do
      let(:original_yaml_content) { "model: {name: x}\nname: kept\n" }
      let(:config) do
        loader = Ltr::ConfigLoader.new(base_config_path: base_config_path.to_s, validate: false)
        loader.hyperparameters = updated_hyperparameters
        loader
      end

      it "raises naming the parent and leaves the file as it was" do
        expect { described_class.call(config, paths: [described_class::HYPERPARAMETERS]) }
          .to raise_error(Ltr::ConfigurationError, /`model`/)
        expect(File.read(base_config_path)).to eq(original_yaml_content)
      end
    end

    context "when the parent key's children are not indented by two spaces" do
      let(:original_yaml_content) { "model:\n    name: m\n" }
      let(:config) do
        loader = Ltr::ConfigLoader.new(base_config_path: base_config_path.to_s, validate: false)
        loader.hyperparameters = updated_hyperparameters
        loader
      end

      it "raises and leaves the file as it was" do
        expect { described_class.call(config, paths: [described_class::HYPERPARAMETERS]) }
          .to raise_error(Ltr::ConfigurationError, /model.*indented by 2/)
        expect(File.read(base_config_path)).to eq(original_yaml_content)
      end
    end

    context "when a hyperparameter value is a hash or an array" do
      let(:updated_hyperparameters) { { "max_depth" => 8, "monotone_constraints" => [1, 0] } }

      it "raises and names the key" do
        expect { described_class.call(config, paths: all_sections) }
          .to raise_error(Ltr::ConfigurationError, /monotone_constraints/)
        expect(File.read(base_config_path)).to eq(original_yaml_content)
      end
    end

    context "when a hyperparameter value is nil" do
      let(:updated_hyperparameters) { { "max_depth" => nil } }

      it "raises and names the key path, and leaves the file as it was" do
        expect { described_class.call(config, paths: all_sections) }
          .to raise_error(ArgumentError, /model\.hyperparameters\.max_depth.*Write `false` or `\[\]` to clear it/)
        expect(File.read(base_config_path)).to eq(original_yaml_content)
      end
    end

    context "when using override config path" do
      let(:override_config_path) { tmp_dir.join("ltr_override_config.yml") }
      let(:config) do
        loader = Ltr::ConfigLoader.new(
          base_config_path: base_config_path.to_s,
          override_config_path: override_config_path.to_s,
          validate: false
        )
        loader.search_time_features = updated_features
        loader.feature_store_features = updated_feature_store_features
        loader.hyperparameters = updated_hyperparameters
        loader
      end

      before do
        File.write(override_config_path, original_yaml_content)
      end

      it "updates the override config file instead of base config" do
        expected_override_content = <<~YAML
          # Main model configuration
          model:
            type: xgboost
            name: test-model
            # Hyperparameters for the model
            hyperparameters:
              eval_metric: ndcg@24
              learning_rate: 0.15
              max_depth: 8
              seed: 1967
              n_estimators: 200

          # Training configuration
          training:
            validation_split: 0.2

          # Feature list for training
          search_time_features:
            - relevancy
            - bm25_description
            - bm25_combined

          # Feature store configuration
          feature_store:
            enabled: true
            features:
              - price
              - purchase_count

          # Evaluation settings
          evaluation:
            metrics:
              - ndcg
              - precision
        YAML

        Ltr::Optimize::UpdateConfig.call(config, paths: without_optimized_features)

        updated_content = File.read(override_config_path)
        expect(updated_content.strip).to eq(expected_override_content.strip)

        base_content = File.read(base_config_path)
        expect(base_content.strip).to eq(original_yaml_content.strip)
      end
    end
  end
end
