# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Ssm::Loader, :aws_ssm do
  let(:ssm_config) do
    {
      "enabled" => true,
      "all_features_param_path" => "/ltr/optimization/all_features",
      "feature_store_features_param_path" => "/ltr/optimization/feature_store_features",
      "hyperparameters_param_path" => "/ltr/optimization/hyperparameters",
    }
  end

  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      ssm: ssm_config
    )
  end

  let(:ssm_client) { instance_double(Aws::SSM::Client) }

  before do
    allow(Aws::SSM::Client).to receive(:new).and_return(ssm_client)
    allow(Ltr.config.logger).to receive(:info)
    allow(ssm_client).to receive(:get_parameter)
  end

  describe "#call" do
    context "when loading all_features only" do
      subject(:loader) { described_class.new(config, load_all_features: true) }

      let(:all_features) { ["feature1", "feature2", "feature3"] }
      let(:all_features_response) { OpenStruct.new(parameter: OpenStruct.new(value: all_features.to_json)) }

      before do
        allow(ssm_client).to receive(:get_parameter).with(name: "/ltr/optimization/all_features").and_return(all_features_response)
      end

      it "successfully loads and returns all_features" do
        result = loader.call

        expect(Aws::SSM::Client).to have_received(:new).with(http_read_timeout: 0.5)
        expect(ssm_client).to have_received(:get_parameter).with(name: "/ltr/optimization/all_features")
        expect(result).to eq({ all_features: all_features })
        expect(Ltr.config.logger).to have_received(:info).with("Loading optimized all_features from SSM: /ltr/optimization/all_features")
        expect(Ltr.config.logger).to have_received(:info).with("Successfully loaded all_features from SSM")
      end

      it "leaves the previous result unchanged when SSM returns a new value" do
        first_result = loader.call
        allow(ssm_client).to receive(:get_parameter).with(name: "/ltr/optimization/all_features")
          .and_return(OpenStruct.new(parameter: OpenStruct.new(value: '["new_feature"]')))

        expect(loader.call).to eq({ all_features: ["new_feature"] })
        expect(first_result).to eq({ all_features: all_features })
      end

      context "when parameter not found" do
        before do
          allow(ssm_client).to receive(:get_parameter).and_raise(Aws::SSM::Errors::ParameterNotFound.new(nil, "Parameter not found"))
        end

        it "raises the original ParameterNotFound exception" do
          expect { loader.call }.to raise_error(Aws::SSM::Errors::ParameterNotFound)
        end
      end
    end

    context "when loading feature_store_features only" do
      subject(:loader) { described_class.new(config, load_feature_store_features: true) }

      let(:feature_store_features) { ["feature4", "feature5", "feature6"] }
      let(:feature_store_features_response) { OpenStruct.new(parameter: OpenStruct.new(value: feature_store_features.to_json)) }

      before do
        allow(ssm_client).to receive(:get_parameter).with(name: "/ltr/optimization/feature_store_features").and_return(feature_store_features_response)
      end

      it "successfully loads and returns feature_store_features" do
        result = loader.call

        expect(ssm_client).to have_received(:get_parameter).with(name: "/ltr/optimization/feature_store_features")
        expect(result).to eq({ feature_store_features: feature_store_features })
        expect(Ltr.config.logger).to have_received(:info).with("Loading optimized feature_store_features from SSM: /ltr/optimization/feature_store_features")
        expect(Ltr.config.logger).to have_received(:info).with("Successfully loaded feature_store_features from SSM")
      end

      context "when parameter not found" do
        before do
          allow(ssm_client).to receive(:get_parameter).and_raise(Aws::SSM::Errors::ParameterNotFound.new(nil, "Parameter not found"))
        end

        it "raises the original ParameterNotFound exception" do
          expect { loader.call }.to raise_error(Aws::SSM::Errors::ParameterNotFound)
        end
      end
    end

    context "when loading hyperparameters only" do
      subject(:loader) { described_class.new(config, load_hyperparameters: true) }

      let(:hyperparameters) { { "learning_rate" => 0.1, "max_depth" => 6, "n_estimators" => 100 } }
      let(:hyperparameters_response) { OpenStruct.new(parameter: OpenStruct.new(value: hyperparameters.to_json)) }

      before do
        allow(ssm_client).to receive(:get_parameter).with(name: "/ltr/optimization/hyperparameters").and_return(hyperparameters_response)
      end

      it "successfully loads and returns hyperparameters" do
        result = loader.call

        expect(ssm_client).to have_received(:get_parameter).with(name: "/ltr/optimization/hyperparameters")
        expect(result).to eq({ hyperparameters: hyperparameters })
        expect(Ltr.config.logger).to have_received(:info).with("Loading optimized hyperparameters from SSM: /ltr/optimization/hyperparameters")
        expect(Ltr.config.logger).to have_received(:info).with("Successfully loaded hyperparameters from SSM")
      end

      context "when parameter not found" do
        before do
          allow(ssm_client).to receive(:get_parameter).and_raise(Aws::SSM::Errors::ParameterNotFound.new(nil, "Parameter not found"))
        end

        it "raises the original ParameterNotFound exception" do
          expect { loader.call }.to raise_error(Aws::SSM::Errors::ParameterNotFound)
        end
      end
    end

    context "when loading multiple components" do
      subject(:loader) { described_class.new(config, load_all_features: true, load_feature_store_features: true, load_hyperparameters: true) }

      let(:all_features) { ["feature1", "feature2", "feature3"] }
      let(:feature_store_features) { ["feature4", "feature5", "feature6"] }
      let(:hyperparameters) { { "learning_rate" => 0.1, "max_depth" => 6, "n_estimators" => 100 } }
      let(:all_features_response) { OpenStruct.new(parameter: OpenStruct.new(value: all_features.to_json)) }
      let(:feature_store_features_response) { OpenStruct.new(parameter: OpenStruct.new(value: feature_store_features.to_json)) }
      let(:hyperparameters_response) { OpenStruct.new(parameter: OpenStruct.new(value: hyperparameters.to_json)) }

      before do
        allow(ssm_client).to receive(:get_parameter).with(name: "/ltr/optimization/all_features").and_return(all_features_response)
        allow(ssm_client).to receive(:get_parameter).with(name: "/ltr/optimization/feature_store_features").and_return(feature_store_features_response)
        allow(ssm_client).to receive(:get_parameter).with(name: "/ltr/optimization/hyperparameters").and_return(hyperparameters_response)
      end

      it "loads and returns all requested components" do
        result = loader.call

        expect(result).to eq({
          all_features: all_features,
          feature_store_features: feature_store_features,
          hyperparameters: hyperparameters,
        })
      end
    end

    context "when loading nothing (all flags false)" do
      subject(:loader) { described_class.new(config) }

      it "returns empty hash without making any SSM calls" do
        result = loader.call

        expect(result).to eq({})
        expect(ssm_client).not_to have_received(:get_parameter)
      end
    end
  end

  describe "validation" do
    context "when parameter paths are not configured" do
      subject(:loader) { described_class.new(config_with_incomplete_ssm, load_all_features: true) }

      let(:incomplete_ssm_config) do
        {
          "enabled" => true,
          "all_features_param_path" => nil,
          "feature_store_features_param_path" => "/ltr/optimization/feature_store_features",
          "hyperparameters_param_path" => "/ltr/optimization/hyperparameters",
        }
      end
      let(:config_with_incomplete_ssm) do
        instance_double(Ltr::ConfigLoader, ssm: incomplete_ssm_config)
      end

      it "raises ArgumentError for missing path" do
        expect { loader.call }.to raise_error(ArgumentError, "SSM all_features path not configured")
      end
    end

    {
      load_feature_store_features: ["feature_store_features_param_path", "SSM feature_store_features path not configured"],
      load_hyperparameters: ["hyperparameters_param_path", "SSM hyperparameters path not configured"],
    }.each do |flag, (path_key, message)|
      context "when #{flag} is requested and #{path_key} is blank" do
        it "raises before creating an SSM client" do
          blank_path_config = instance_double(Ltr::ConfigLoader, ssm: ssm_config.merge(path_key => ""))

          expect { described_class.new(blank_path_config, flag => true).call }.to raise_error(ArgumentError, message)
          expect(Aws::SSM::Client).not_to have_received(:new)
        end
      end
    end

    it "does not require a path for a component that is not requested" do
      partial_config = instance_double(Ltr::ConfigLoader, ssm: ssm_config.merge("all_features_param_path" => nil))
      allow(ssm_client).to receive(:get_parameter)
        .with(name: "/ltr/optimization/feature_store_features")
        .and_return(OpenStruct.new(parameter: OpenStruct.new(value: ["feature4"].to_json)))

      result = described_class.new(partial_config, load_feature_store_features: true).call

      expect(result).to eq({ feature_store_features: ["feature4"] })
    end
  end
end
