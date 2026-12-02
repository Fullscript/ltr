# frozen_string_literal: true

# Packages the model and inference code into a tarball and uploads it to S3.

require "fileutils"
require "open3"
require "tmpdir"

class Ltr::Deploy::ModelPackager
  ARTIFACTS_DIR = File.expand_path("artifacts", __dir__).freeze
  CODE_FILES = %w[inference.py requirements.txt].freeze
  MODEL_FILE_NAME = "xgboost-model.ubj"
  CODE_DIR_NAME = "code"
  TARBALL_NAME = "model.tar.gz"

  def initialize(booster:, bucket:, stamped_model_name:, features:, feature_store_data: nil)
    @booster = booster
    @bucket = bucket
    @stamped_model_name = stamped_model_name
    @features = features
    @feature_store_data = feature_store_data
  end

  # Returns the S3 uri that `upload_model_tarball` writes to. It uploads nothing itself.
  def model_s3_uri
    @model_s3_uri ||= "s3://#{bucket}/#{s3_model_key}"
  end

  # Builds the tarball in a temp folder, so nothing is written inside the installed gem.
  # The tarball holds the model at the root, then `code/` with `inference.py`, `requirements.txt` and `features.json`.
  # It also holds `code/feature_store.json` when feature store data was given.
  # Returns the tarball path. The file stays in its own temp folder until `upload_model_tarball` deletes it.
  # Raises when `code/inference.py` is missing, or `Ltr::Error` with the command and its stderr when `tar` fails.
  def package_model_and_code
    raise "Missing inference.py at #{inference_path}" unless File.exist?(inference_path)

    @output_dir = Dir.mktmpdir("ltr-model-tarball")
    tarball_path = Dir.mktmpdir("ltr-model-build") do |build_dir|
      stage_files(build_dir)
      run_tar(build_dir, File.join(@output_dir, TARBALL_NAME))
    end
    packaged = true
    tarball_path
  ensure
    FileUtils.rm_rf(@output_dir) if @output_dir && !packaged
  end

  # Uploads the tarball to S3, then deletes the temp folder from `package_model_and_code`. The folder is deleted if the upload raises too.
  def upload_model_tarball(tarball_path)
    File.open(tarball_path, "rb") do |file|
      Ltr.config.s3_client.put_object(
        bucket: bucket,
        key: s3_model_key,
        body: file,
        content_type: "application/gzip"
      )
    end
  ensure
    FileUtils.rm_rf(@output_dir) if @output_dir
  end

  private

    attr_reader :booster, :bucket, :stamped_model_name, :features, :feature_store_data

    def s3_model_key
      @s3_model_key ||= "ltr/models/#{stamped_model_name}/model.tar.gz"
    end

    def inference_path
      File.join(ARTIFACTS_DIR, CODE_DIR_NAME, "inference.py")
    end

    def stage_files(build_dir)
      code_dir = File.join(build_dir, CODE_DIR_NAME)
      FileUtils.mkdir_p(code_dir)
      CODE_FILES.each { |name| FileUtils.cp(File.join(ARTIFACTS_DIR, CODE_DIR_NAME, name), code_dir) }
      booster.save_model(File.join(build_dir, MODEL_FILE_NAME))
      File.write(File.join(code_dir, "features.json"), JSON.pretty_generate(features.call))
      File.write(File.join(code_dir, "feature_store.json"), JSON.pretty_generate(feature_store_data)) if feature_store_data
    end

    def run_tar(build_dir, tarball_path)
      command = ["tar", "-czf", tarball_path, MODEL_FILE_NAME, CODE_DIR_NAME]
      _stdout, stderr, status = Open3.capture3(*command, chdir: build_dir)
      raise Ltr::Error, "`#{command.join(" ")}` failed with exit status #{status.exitstatus.inspect}: #{stderr.strip}" unless status.success?

      tarball_path
    end
end
