# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Ssm::Saver, :aws_ssm do
  let(:all_features) { ["feature1", "feature2", "feature3"] }
  let(:feature_store_features) { ["feature4", "feature5", "feature6"] }
  let(:hyperparameters) { { "learning_rate" => 0.1, "max_depth" => 6, "n_estimators" => 100 } }
  let(:ssm_config) do
    {
      "all_features_param_path" => "/ltr/optimization/all_features",
      "feature_store_features_param_path" => "/ltr/optimization/feature_store_features",
      "hyperparameters_param_path" => "/ltr/optimization/hyperparameters",
    }
  end

  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      all_features: all_features,
      feature_store_features: feature_store_features,
      hyperparameters: hyperparameters,
      ssm: ssm_config
    )
  end

  let(:ssm_client) { instance_double(Aws::SSM::Client) }

  before do
    allow(Aws::SSM::Client).to receive(:new).and_return(ssm_client)
    allow(ssm_client).to receive(:put_parameter)
    allow(Ltr.config.logger).to receive(:info)
  end

  describe "#call" do
    subject(:service) { described_class.new(config) }

    context "when a value is larger than an Advanced parameter can hold" do
      let(:all_features) { Array.new(1000) { |i| "feature_number_#{i}" } }

      it "raises before it writes any parameter" do
        expect { service.call }.to raise_error(ArgumentError, /all_features.*8192/)

        expect(ssm_client).not_to have_received(:put_parameter)
      end
    end

    context "when a value is exactly 8192 bytes" do
      let(:all_features) { ["a" * (Ltr::Ssm::Saver::MAX_VALUE_BYTES - 4)] }

      it "writes all three parameters" do
        expect(all_features.to_json.bytesize).to eq(Ltr::Ssm::Saver::MAX_VALUE_BYTES)

        service.call

        expect(ssm_client).to have_received(:put_parameter).exactly(3).times
      end
    end

    context "with valid configuration" do
      it "successfully saves all_features, feature_store_features, and hyperparameters to SSM" do
        service.call

        expect(Aws::SSM::Client).to have_received(:new).with(http_read_timeout: 0.5)
        expect(ssm_client).to have_received(:put_parameter).with(
          name: "/ltr/optimization/all_features",
          value: all_features.to_json,
          type: "String",
          tier: "Intelligent-Tiering",
          overwrite: true,
          description: "Optimized all_features for LTR model"
        )
        expect(ssm_client).to have_received(:put_parameter).with(
          name: "/ltr/optimization/feature_store_features",
          value: feature_store_features.to_json,
          type: "String",
          tier: "Intelligent-Tiering",
          overwrite: true,
          description: "Optimized feature_store_features for LTR model"
        )
        expect(ssm_client).to have_received(:put_parameter).with(
          name: "/ltr/optimization/hyperparameters",
          value: hyperparameters.to_json,
          type: "String",
          tier: "Intelligent-Tiering",
          overwrite: true,
          description: "Optimized hyperparameters for LTR model"
        )
      end

      it "logs successful saves" do
        service.call

        expect(Ltr.config.logger).to have_received(:info).with("Successfully saved optimized all_features to SSM: /ltr/optimization/all_features")
        expect(Ltr.config.logger).to have_received(:info).with("Successfully saved optimized feature_store_features to SSM: /ltr/optimization/feature_store_features")
        expect(Ltr.config.logger).to have_received(:info).with("Successfully saved optimized hyperparameters to SSM: /ltr/optimization/hyperparameters")
      end
    end

    context "when feature_store_features is an empty list" do
      let(:feature_store_features) { [] }

      it "writes an empty list, because a model may store no features" do
        service.call

        expect(ssm_client).to have_received(:put_parameter)
          .with(hash_including(name: "/ltr/optimization/feature_store_features", value: "[]"))
      end
    end

    describe "validation errors" do
      context "when all_features are empty" do
        subject(:service) { described_class.new(empty_all_features_config) }

        let(:empty_all_features_config) do
          instance_double(
            Ltr::ConfigLoader,
            all_features: [],
            feature_store_features: feature_store_features,
            hyperparameters: hyperparameters,
            ssm: ssm_config
          )
        end

        it "raises ArgumentError" do
          expect { service.call }.to raise_error(ArgumentError, "all_features cannot be empty")
        end
      end

      [{}, "", false, nil].each do |invalid|
        context "when feature_store_features is #{invalid.inspect}" do
          subject(:service) { described_class.new(invalid_store_config) }

          let(:invalid_store_config) do
            instance_double(
              Ltr::ConfigLoader,
              all_features: all_features,
              feature_store_features: invalid,
              hyperparameters: hyperparameters,
              ssm: ssm_config
            )
          end

          it "raises ArgumentError" do
            expect { service.call }.to raise_error(ArgumentError, "feature_store_features cannot be empty")
          end
        end
      end

      context "when hyperparameters are empty" do
        subject(:service) { described_class.new(empty_hyperparameters_config) }

        let(:empty_hyperparameters_config) do
          instance_double(
            Ltr::ConfigLoader,
            all_features: all_features,
            feature_store_features: feature_store_features,
            hyperparameters: {},
            ssm: ssm_config
          )
        end

        it "raises ArgumentError" do
          expect { service.call }.to raise_error(ArgumentError, "hyperparameters cannot be empty")
        end
      end

      context "when SSM all_features path is not configured" do
        subject(:service) { described_class.new(missing_all_features_path_config) }

        let(:missing_all_features_path_config) do
          instance_double(
            Ltr::ConfigLoader,
            all_features: all_features,
            feature_store_features: feature_store_features,
            hyperparameters: hyperparameters,
            ssm: {
              "feature_store_features_param_path" => "/ltr/optimization/feature_store_features",
              "hyperparameters_param_path" => "/ltr/optimization/hyperparameters",
            }
          )
        end

        it "raises ArgumentError" do
          expect { service.call }.to raise_error(ArgumentError, "SSM all_features path not configured")
        end
      end

      context "when SSM feature store features path is not configured" do
        subject(:service) { described_class.new(missing_feature_store_features_path_config) }

        let(:missing_feature_store_features_path_config) do
          instance_double(
            Ltr::ConfigLoader,
            all_features: all_features,
            feature_store_features: feature_store_features,
            hyperparameters: hyperparameters,
            ssm: {
              "all_features_param_path" => "/ltr/optimization/all_features",
              "hyperparameters_param_path" => "/ltr/optimization/hyperparameters",
            }
          )
        end

        it "raises ArgumentError" do
          expect { service.call }.to raise_error(ArgumentError, "SSM feature_store_features path not configured")
        end
      end

      context "when SSM hyperparameters path is not configured" do
        subject(:service) { described_class.new(missing_hyperparameters_path_config) }

        let(:missing_hyperparameters_path_config) do
          instance_double(
            Ltr::ConfigLoader,
            all_features: all_features,
            feature_store_features: feature_store_features,
            hyperparameters: hyperparameters,
            ssm: {
              "all_features_param_path" => "/ltr/optimization/all_features",
              "feature_store_features_param_path" => "/ltr/optimization/feature_store_features",
            }
          )
        end

        it "raises ArgumentError" do
          expect { service.call }.to raise_error(ArgumentError, "SSM hyperparameters path not configured")
        end
      end
    end

    context "when AWS SSM call fails" do
      subject(:service) { described_class.new(config) }

      before do
        allow(ssm_client).to receive(:put_parameter).with(
          name: "/ltr/optimization/all_features",
          value: all_features.to_json,
          type: "String",
          tier: "Intelligent-Tiering",
          overwrite: true,
          description: "Optimized all_features for LTR model"
        ).and_raise(StandardError.new("Access denied"))
      end

      it "propagates the AWS error" do
        expect { service.call }.to raise_error(StandardError, "Access denied")
      end
    end
  end
end
