# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Configuration do
  subject(:configuration) { described_class.new }

  describe "#logger" do
    it "uses Rails.logger when Rails is defined" do
      rails_logger = Logger.new(File::NULL)
      stub_const("Rails", class_double("Rails", logger: rails_logger))

      expect(configuration.logger).to be(rails_logger)
    end
  end

  describe "#s3_client", :aws_s3 do
    it "calls the configured builder each time a client is needed" do
      clients = { "us" => instance_double(Aws::S3::Client), "ca" => instance_double(Aws::S3::Client) }
      region = "us"
      configuration.s3_client_builder = -> { clients.fetch(region) }

      expect(configuration.s3_client).to be(clients["us"])
      region = "ca"
      expect(configuration.s3_client).to be(clients["ca"])
    end

    it "builds one default Aws::S3::Client and reuses it" do
      client = instance_double(Aws::S3::Client)
      allow(Aws::S3::Client).to receive(:new).and_return(client)

      expect([configuration.s3_client, configuration.s3_client]).to all(be(client))
      expect(Aws::S3::Client).to have_received(:new).once
    end
  end

  describe "#report_error" do
    it "passes the error and context to the configured reporter" do
      reporter = instance_double(Proc, call: nil)
      error = StandardError.new("boom")
      configuration.error_reporter = reporter

      configuration.report_error(error, message: "while deploying")

      expect(reporter).to have_received(:call).with(error, { message: "while deploying" })
    end

    it "does nothing when no reporter is configured" do
      expect { configuration.report_error(StandardError.new("boom")) }.not_to raise_error
    end
  end

  describe "#opensearch_connect_options" do
    it "uses port 443 for an https url without a port and carries the credentials and timeouts" do
      options = configuration.opensearch_connect_options("https://search.example.com", "user", "secret")

      expect(options[:hosts]).to eq([
        { host: "search.example.com", port: 443, scheme: "https", user: "user", password: "secret" },
      ])
      expect(options[:transport_options]).to eq(
        request: { timeout: described_class::OPENSEARCH_REQUEST_TIMEOUT, open_timeout: described_class::OPENSEARCH_OPEN_TIMEOUT }
      )
    end

    it "keeps the url's own port for an https url" do
      options = configuration.opensearch_connect_options("https://localhost:9200", "user", "secret")

      expect(options[:hosts].first).to include(port: 9200, scheme: "https")
    end

    it "keeps the url's own port for an http url" do
      options = configuration.opensearch_connect_options("http://localhost:9200", "user", "secret")

      expect(options[:hosts].first).to include(port: 9200, scheme: "http")
    end

    it "calls the configured builder with the url, user and password" do
      builder = instance_double(Proc, call: { from: :host })
      configuration.opensearch_connect_options_builder = builder

      expect(configuration.opensearch_connect_options("https://h", "u", "p")).to eq({ from: :host })
      expect(builder).to have_received(:call).with("https://h", "u", "p")
    end
  end
end
