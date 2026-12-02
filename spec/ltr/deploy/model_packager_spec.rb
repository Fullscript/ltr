# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe Ltr::Deploy::ModelPackager do
  let(:artifacts_dir) { Dir.mktmpdir("model-packager-artifacts") }
  let(:booster) { instance_double(XGBoost::Booster) }
  let(:feature_store_data) { nil }
  let(:packager) do
    described_class.new(
      booster: booster,
      bucket: "model-bucket",
      stamped_model_name: "my-model-20240101",
      features: -> { ["f1", "f2"] },
      feature_store_data: feature_store_data
    )
  end

  before do
    FileUtils.mkdir_p(File.join(artifacts_dir, "code"))
    stub_const("Ltr::Deploy::ModelPackager::ARTIFACTS_DIR", artifacts_dir)
    allow(booster).to receive(:save_model) { |path| File.write(path, "model-bytes") }
  end

  after { FileUtils.rm_rf(artifacts_dir) }

  def tarball_entries(tarball_path)
    IO.popen(["tar", "-tzf", tarball_path], &:read).split("\n").reject { |entry| entry.end_with?("/") }
  end

  def read_from_tarball(tarball_path, entry)
    IO.popen(["tar", "-xzOf", tarball_path, entry], &:read)
  end

  def artifacts_snapshot
    Dir.glob("**/*", base: artifacts_dir).sort
  end

  describe "#model_s3_uri" do
    it "points at the model tarball under the stamped model name" do
      expect(packager.model_s3_uri).to eq("s3://model-bucket/ltr/models/my-model-20240101/model.tar.gz")
    end
  end

  describe "#package_model_and_code" do
    context "when code/inference.py is missing" do
      it "raises and never saves the model" do
        expect { packager.package_model_and_code }
          .to raise_error(RuntimeError, "Missing inference.py at #{File.join(artifacts_dir, "code", "inference.py")}")

        expect(booster).not_to have_received(:save_model)
      end
    end

    context "when code/inference.py exists" do
      before do
        File.write(File.join(artifacts_dir, "code", "inference.py"), "print('infer')")
        File.write(File.join(artifacts_dir, "code", "requirements.txt"), "xgboost==3.0.3")
      end

      after { FileUtils.rm_rf(@tarball_dir) if @tarball_dir }

      def package
        tarball_path = packager.package_model_and_code
        expect(tarball_path).to start_with(Dir.tmpdir)
        @tarball_dir = File.dirname(tarball_path)
        tarball_path
      end

      it "returns a tarball path outside the artifacts folder" do
        tarball_path = package

        expect(File.basename(tarball_path)).to eq("model.tar.gz")
        expect(File.exist?(tarball_path)).to be(true)
        expect(tarball_path).not_to start_with(artifacts_dir)
      end

      it "packs the model at the root and the code folder with the pretty-printed features.json" do
        tarball_path = package

        expect(tarball_entries(tarball_path)).to contain_exactly(
          "xgboost-model.ubj", "code/inference.py", "code/requirements.txt", "code/features.json"
        )
        expect(read_from_tarball(tarball_path, "xgboost-model.ubj")).to eq("model-bytes")
        expect(read_from_tarball(tarball_path, "code/features.json")).to eq(JSON.pretty_generate(["f1", "f2"]))
        expect(read_from_tarball(tarball_path, "code/inference.py")).to eq("print('infer')")
        expect(read_from_tarball(tarball_path, "code/requirements.txt")).to eq("xgboost==3.0.3")
      end

      it "leaves the artifacts folder as it was" do
        File.write(File.join(artifacts_dir, "code", "stray.pyc"), "junk")
        before_files = artifacts_snapshot

        tarball_path = package

        expect(artifacts_snapshot).to eq(before_files)
        expect(tarball_entries(tarball_path)).not_to include("code/stray.pyc")
      end

      it "does not change the working directory" do
        allow(Dir).to receive(:chdir).and_raise("chdir called")

        expect { package }.not_to raise_error
      end

      it "removes the build folder and the tarball folder when the booster raises" do
        allow(booster).to receive(:save_model).and_raise("save failed")
        folders_before = Dir.glob(File.join(Dir.tmpdir, "ltr-model-*"))

        expect { packager.package_model_and_code }.to raise_error("save failed")

        expect(Dir.glob(File.join(Dir.tmpdir, "ltr-model-*"))).to eq(folders_before)
      end

      it "removes the build folder and the tarball folder when the booster raises an Interrupt" do
        allow(booster).to receive(:save_model).and_raise(Interrupt)
        folders_before = Dir.glob(File.join(Dir.tmpdir, "ltr-model-*"))

        expect { packager.package_model_and_code }.to raise_error(Interrupt)

        expect(Dir.glob(File.join(Dir.tmpdir, "ltr-model-*"))).to eq(folders_before)
      end

      it "raises an Ltr::Error naming the command and the tar stderr when tar fails" do
        allow(booster).to receive(:save_model)
        folders_before = Dir.glob(File.join(Dir.tmpdir, "ltr-model-*"))

        expect { packager.package_model_and_code }
          .to raise_error(Ltr::Error, /`tar -czf .+model\.tar\.gz xgboost-model\.ubj code` failed with exit status \d+: .*xgboost-model\.ubj/)

        expect(Dir.glob(File.join(Dir.tmpdir, "ltr-model-*"))).to eq(folders_before)
      end

      it "does not ship a feature_store.json left behind in the artifacts folder" do
        File.write(File.join(artifacts_dir, "code", "feature_store.json"), "{}")

        expect(tarball_entries(package)).not_to include("code/feature_store.json")
      end

      context "when feature store data is given" do
        let(:feature_store_data) { { "f1" => { "1" => 0.5 } } }

        it "packs feature_store.json" do
          tarball_path = package

          expect(tarball_entries(tarball_path)).to include("code/feature_store.json")
          expect(read_from_tarball(tarball_path, "code/feature_store.json"))
            .to eq(JSON.pretty_generate(feature_store_data))
        end
      end

      context "when no feature store data is given" do
        it "leaves feature_store.json out of the tarball" do
          expect(tarball_entries(package)).not_to include("code/feature_store.json")
        end
      end
    end
  end

  describe "#upload_model_tarball", :aws_s3 do
    let(:s3_client) { instance_double(Aws::S3::Client) }
    let(:tarball_path) { packager.package_model_and_code }

    before do
      File.write(File.join(artifacts_dir, "code", "inference.py"), "print('infer')")
      File.write(File.join(artifacts_dir, "code", "requirements.txt"), "xgboost==3.0.3")
      allow(Ltr.config).to receive(:s3_client).and_return(s3_client)
    end

    after { FileUtils.rm_rf(File.dirname(tarball_path)) if tarball_path.start_with?(Dir.tmpdir) }

    it "uploads the tarball bytes to the model key and deletes the local file and its folder" do
      uploaded = nil
      allow(s3_client).to receive(:put_object) { |**args| uploaded = args.merge(body: args[:body].read) }
      expected_bytes = File.binread(tarball_path)

      packager.upload_model_tarball(tarball_path)

      expect(uploaded).to eq(
        bucket: "model-bucket",
        key: "ltr/models/my-model-20240101/model.tar.gz",
        body: expected_bytes,
        content_type: "application/gzip"
      )
      expect(File.exist?(tarball_path)).to be(false)
      expect(Dir.exist?(File.dirname(tarball_path))).to be(false)
    end

    it "removes the local tarball when the upload fails" do
      allow(s3_client).to receive(:put_object).and_raise(StandardError, "upload failed")

      expect { packager.upload_model_tarball(tarball_path) }.to raise_error(StandardError, "upload failed")

      expect(File.exist?(tarball_path)).to be(false)
      expect(Dir.exist?(File.dirname(tarball_path))).to be(false)
    end

    it "leaves a folder it did not create alone" do
      other_dir = Dir.mktmpdir("other-output")
      other_path = File.join(other_dir, "model.tar.gz")
      File.write(other_path, "bytes")
      allow(s3_client).to receive(:put_object)
      packager.package_model_and_code

      packager.upload_model_tarball(other_path)

      expect(File.exist?(other_path)).to be(true)
    ensure
      FileUtils.rm_rf(other_dir)
    end
  end
end
