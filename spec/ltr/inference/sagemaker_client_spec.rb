# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Inference::SagemakerClient, :aws_sagemakerruntime do
  let(:payload) do
    {
      "event" => "ranking",
      "user" => "customer",
      "fields" => [{ "name" => "query", "value" => "omega" }],
      "items" => [{ "id" => "58856", "fields" => [{ "name" => "feature1", "value" => 1.23 }] }],
    }
  end

  let(:config) do
    instance_double(
      Ltr::ConfigLoader,
      model_name: "ltr",
      inference: { "sagemaker" => { "open_timeout" => 0.5, "read_timeout" => 0.5 } }
    )
  end

  let(:response_json) do
    {
      "items" => [
        { "item" => "58856", "score" => -0.0018510152585804462 },
      ],
      "took_seconds" => 0.0006,
    }.to_json
  end

  let(:sagemaker_response) do
    instance_double(
      Aws::SageMakerRuntime::Types::InvokeEndpointOutput,
      body: instance_double(StringIO, read: response_json)
    )
  end

  let(:sagemaker_client_spy) do
    instance_double(Aws::SageMakerRuntime::Client, invoke_endpoint: sagemaker_response)
  end

  before do
    allow(Aws::SageMakerRuntime::Client).to receive(:new).and_return(sagemaker_client_spy)
  end

  describe "#call" do
    context "with custom timeouts in config" do
      let(:config) do
        instance_double(
          Ltr::ConfigLoader,
          model_name: "ltr",
          inference: { "sagemaker" => { "open_timeout" => 2.0, "read_timeout" => 3.0 } }
        )
      end

      it "uses configured timeout values" do
        described_class.call(payload, config)

        expect(Aws::SageMakerRuntime::Client).to have_received(:new).with(http_open_timeout: 2.0, http_read_timeout: 3.0)
      end
    end

    context "when the config has no sagemaker settings" do
      let(:config) do
        instance_double(Ltr::ConfigLoader, model_name: "ltr", inference: {})
      end

      it "uses the default timeouts" do
        described_class.call(payload, config)

        expect(Aws::SageMakerRuntime::Client).to have_received(:new).with(http_open_timeout: 0.5, http_read_timeout: 0.5)
      end
    end

    context "when the config sets only one timeout" do
      let(:config) do
        instance_double(
          Ltr::ConfigLoader,
          model_name: "ltr",
          inference: { "sagemaker" => { "read_timeout" => 3.0 } }
        )
      end

      it "defaults the other one" do
        described_class.call(payload, config)

        expect(Aws::SageMakerRuntime::Client).to have_received(:new).with(http_open_timeout: 0.5, http_read_timeout: 3.0)
      end
    end

    context "without a config" do
      it "invokes the custom endpoint with the default timeouts" do
        result = described_class.call(payload, nil, "ranker-custom-endpoint")

        expect(Aws::SageMakerRuntime::Client).to have_received(:new).with(http_open_timeout: 0.5, http_read_timeout: 0.5)
        expect(sagemaker_client_spy).to have_received(:invoke_endpoint).with(
          endpoint_name: "ranker-custom-endpoint",
          content_type: "application/json",
          body: payload.to_json
        )
        expect(result["items"].first["item"]).to eq("58856")
      end

      it "raises ArgumentError before calling SageMaker when no custom endpoint is given" do
        expect { described_class.call(payload, nil) }
          .to raise_error(ArgumentError, "custom_model_endpoint is required when config is nil")
        expect(sagemaker_client_spy).not_to have_received(:invoke_endpoint)
      end
    end

    context "without a custom endpoint" do
      it "uses the default derived endpoint and returns parsed JSON" do
        result = described_class.call(payload, config)

        expect(sagemaker_client_spy).to have_received(:invoke_endpoint).with(
          endpoint_name: "ltr-endpoint",
          content_type: "application/json",
          body: payload.to_json
        )
        expect(result["items"]).to eq(
          [
            { "item" => "58856", "score" => -0.0018510152585804462 },
          ]
        )
        expect(result["took_seconds"]).to eq(0.0006)
      end

      it "falls back to default when custom endpoint is an empty string" do
        described_class.call(payload, config, "")
        expect(sagemaker_client_spy).to have_received(:invoke_endpoint).with(
          hash_including(endpoint_name: "ltr-endpoint")
        )
      end
    end

    context "with a custom endpoint" do
      it "uses the provided custom endpoint" do
        custom = "ltr-custom-endpoint"
        result = described_class.call(payload, config, custom)

        expect(sagemaker_client_spy).to have_received(:invoke_endpoint).with(
          endpoint_name: custom,
          content_type: "application/json",
          body: payload.to_json
        )
        expect(result["items"].first["item"]).to eq("58856")
      end
    end
  end
end
