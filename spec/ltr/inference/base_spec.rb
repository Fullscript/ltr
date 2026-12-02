# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Inference::Base do
  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      model_name: "ltr-test-model",
      all_features: ["feature_1", "feature_2"],
      local_deploy_enabled?: local_deploy_enabled,
      local_deploy_path: "/path/to/model.ubj"
    )
  end

  let(:local_deploy_enabled) { false }

  let(:payload) do
    {
      "event" => "ranking",
      "user" => "customer",
      "fields" => [{ "name" => "query", "value" => "omega" }],
      "items" => [{ "id" => "123", "fields" => [{ "name" => "feature1", "value" => 1.23 }] }],
    }
  end

  let(:expected_result) do
    {
      "items" => [
        { "item" => "123", "score" => 0.8 },
      ],
      "took_seconds" => 0.0006,
    }
  end

  describe "#call" do
    context "when deploy.local is true" do
      let(:local_deploy_enabled) { true }

      it "delegates to LocalReranker" do
        allow(Ltr::Inference::LocalReranker).to receive(:call).and_return(expected_result)

        result = described_class.call(payload["items"], config)

        expect(Ltr::Inference::LocalReranker).to have_received(:call).with(
          payload["items"],
          config,
          nil
        )
        expect(result).to eq(expected_result)
      end

      it "passes custom_model_path option to LocalReranker" do
        custom_path = "/custom/model/path"
        allow(Ltr::Inference::LocalReranker).to receive(:call).and_return(expected_result)

        described_class.call(payload["items"], config, custom_model_path: custom_path)

        expect(Ltr::Inference::LocalReranker).to have_received(:call).with(
          payload["items"],
          config,
          custom_path
        )
      end
    end

    context "when deploy.local is false" do
      it "delegates to SagemakerClient" do
        allow(Ltr::Inference::SagemakerClient).to receive(:call).and_return(expected_result)

        result = described_class.call(payload, config)

        expect(Ltr::Inference::SagemakerClient).to have_received(:call).with(payload, config, nil)
        expect(result).to eq(expected_result)
      end

      it "passes custom_model_endpoint option to SagemakerClient" do
        custom_endpoint = "custom-endpoint"
        allow(Ltr::Inference::SagemakerClient).to receive(:call).and_return(expected_result)

        described_class.call(payload, config, custom_model_endpoint: custom_endpoint)

        expect(Ltr::Inference::SagemakerClient).to have_received(:call).with(payload, config, custom_endpoint)
      end
    end

    context "when backend_type is explicitly overridden" do
      it "uses local when backend_type is 'local'" do
        allow(Ltr::Inference::LocalReranker).to receive(:call).and_return(expected_result)

        described_class.call(payload["items"], config, "local")

        expect(Ltr::Inference::LocalReranker).to have_received(:call).with(
          payload["items"],
          config,
          nil
        )
      end

      it "raises ArgumentError for an invalid backend_type" do
        expect {
          described_class.call(payload, config, "invalid_backend")
        }.to raise_error(
          ArgumentError,
          "Unknown backend type: invalid_backend. Must be 'local' or 'sagemaker'"
        )
      end
    end
  end
end
