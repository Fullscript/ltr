# frozen_string_literal: true

# Holds the gem wide settings such as the logger, S3 client, root path and error reporter.

class Ltr::Configuration
  OPENSEARCH_REQUEST_TIMEOUT = 20
  OPENSEARCH_OPEN_TIMEOUT = 60

  attr_writer :logger, :s3_client_builder, :error_reporter
  # The object that `report_error` calls with the error and its context hash. It is nil by default.
  attr_reader :error_reporter
  attr_writer :opensearch_connect_options_builder

  # Returns the logger. It defaults to the Rails logger when Rails is loaded, else a logger on stdout.
  def logger
    @logger ||= default_logger
  end

  # Returns the S3 client. It calls `s3_client_builder` each time when that is set.
  # Otherwise it returns an `Aws::S3::Client` that is built once and reused.
  def s3_client
    @s3_client_builder ? @s3_client_builder.call : default_s3_client
  end

  # Passes the error and its context to the error reporter. Does nothing when no reporter is set.
  def report_error(error, context = {})
    error_reporter&.call(error, context)
  end

  # Returns the root path that relative config paths resolve against. Defaults to the current directory.
  def root
    @root ||= Pathname.new(Dir.pwd)
  end

  # Sets the root path for relative config paths. A relative path is made absolute now, so a later `Dir.chdir` does not move the root.
  def root=(path)
    @root = Pathname.new(path).expand_path
  end

  # Returns the OpenSearch client options for the url, user and password. It calls `opensearch_connect_options_builder` when that is set.
  # Otherwise it builds one host with request timeouts, and uses the url's port. That is 443 for an https url without a port.
  def opensearch_connect_options(url, user, password)
    if @opensearch_connect_options_builder
      @opensearch_connect_options_builder.call(url, user, password)
    else
      default_opensearch_connect_options(url, user, password)
    end
  end

  private

    def default_logger
      (defined?(::Rails) && ::Rails.logger) ? ::Rails.logger : Logger.new($stdout)
    end

    def default_s3_client
      @default_s3_client ||= begin
        Ltr::OptionalDependency.require!("aws-sdk-s3", feature: "the default S3 client")
        Aws::S3::Client.new
      end
    end

    def default_opensearch_connect_options(url, user, password)
      uri = URI.parse(url)

      {
        hosts: [
          {
            host: uri.host,
            port: uri.port,
            scheme: uri.scheme,
            user: user,
            password: password,
          },
        ],
        transport_options: {
          request: {
            timeout: OPENSEARCH_REQUEST_TIMEOUT,
            open_timeout: OPENSEARCH_OPEN_TIMEOUT,
          },
        },
      }
    end
end
