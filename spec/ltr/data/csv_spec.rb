# frozen_string_literal: true

require "spec_helper"

RSpec.describe Ltr::Data::Csv do
  def read(content)
    Tempfile.create(["dataset", ".csv"]) do |file|
      file.write(content)
      file.flush

      described_class.read(instance_double(Ltr::ConfigLoader, modelling_dataset_path: file.path, doc_id_field: "doc_id"))
    end
  end

  describe ".read" do
    let(:csv_content) { "col1,col2\n1,2\n" }

    context "when dataset_path is local" do
      let(:config) { instance_double(Ltr::ConfigLoader, modelling_dataset_path: "/path/to/dataset.csv", doc_id_field: "doc_id") }

      before do
        allow(File).to receive(:exist?).and_call_original
      end

      context "when gzip file exists" do
        let(:gzip_content) { Zlib.gzip(csv_content) }

        before do
          allow(File).to receive(:exist?).with("/path/to/dataset.csv.gz").and_return(true)
          allow(File).to receive(:exist?).with("/path/to/dataset.csv").and_return(false)
          allow(File).to receive(:open).and_call_original
          allow(File).to receive(:open).with("/path/to/dataset.csv.gz", "rb").and_yield(StringIO.new(gzip_content))
        end

        it "decompresses and parses the gzip file" do
          result = described_class.read(config)

          expect(result).to eq(Rover::DataFrame.new({ "col1" => [1], "col2" => [2] }))
        end
      end

      context "when only uncompressed file exists" do
        before do
          allow(File).to receive(:exist?).with("/path/to/dataset.csv.gz").and_return(false)
          allow(File).to receive(:exist?).with("/path/to/dataset.csv").and_return(true)
          allow(File).to receive(:open).and_call_original
          allow(File).to receive(:open).with("/path/to/dataset.csv", "rb").and_yield(StringIO.new(csv_content))
        end

        it "parses the uncompressed file" do
          result = described_class.read(config)

          expect(result).to eq(Rover::DataFrame.new({ "col1" => [1], "col2" => [2] }))
        end
      end

      context "when neither file exists" do
        before do
          allow(File).to receive(:exist?).with("/path/to/dataset.csv.gz").and_return(false)
          allow(File).to receive(:exist?).with("/path/to/dataset.csv").and_return(false)
        end

        it "raises" do
          expect { described_class.read(config) }
            .to raise_error(Ltr::InvalidDatasetError, /Dataset file not found/)
        end
      end
    end

    context "when dataset_path is S3", :aws_s3 do
      let(:s3_config) do
        instance_double(Ltr::ConfigLoader, modelling_dataset_path: "s3://bucket/path/to/dataset.csv", doc_id_field: "doc_id")
      end
      let(:s3_client_double) { instance_double(Aws::S3::Client) }
      let(:expected) { Rover::DataFrame.new({ "col1" => [1], "col2" => [2] }) }

      before do
        allow(Ltr.config).to receive(:s3_client).and_return(s3_client_double)
      end

      context "when gzip file exists" do
        let(:gzip_content) { Zlib.gzip(csv_content) }

        before do
          response = instance_double(Aws::S3::Types::GetObjectOutput, body: StringIO.new(gzip_content))
          allow(s3_client_double).to receive(:get_object)
            .with(bucket: "bucket", key: "path/to/dataset.csv.gz")
            .and_return(response)
        end

        it "decompresses and parses the gzip object" do
          result = described_class.read(s3_config)

          expect(s3_client_double).to have_received(:get_object).with(bucket: "bucket", key: "path/to/dataset.csv.gz")
          expect(result).to eq(expected)
        end
      end

      context "when the compressed fetch fails with another AWS error" do
        before do
          allow(s3_client_double).to receive(:get_object)
            .with(bucket: "bucket", key: "path/to/dataset.csv.gz")
            .and_raise(Aws::S3::Errors::AccessDenied.new(nil, "denied"))
          allow(s3_client_double).to receive(:get_object)
            .with(bucket: "bucket", key: "path/to/dataset.csv")
        end

        it "raises the error and does not fall back to the plain key" do
          expect { described_class.read(s3_config) }.to raise_error(Aws::S3::Errors::AccessDenied, "denied")
          expect(s3_client_double).not_to have_received(:get_object).with(bucket: "bucket", key: "path/to/dataset.csv")
        end
      end

      context "when only uncompressed file exists" do
        before do
          allow(s3_client_double).to receive(:get_object)
            .with(bucket: "bucket", key: "path/to/dataset.csv.gz")
            .and_raise(Aws::S3::Errors::NoSuchKey.new(nil, "Not found"))

          response = instance_double(Aws::S3::Types::GetObjectOutput, body: StringIO.new(csv_content))
          allow(s3_client_double).to receive(:get_object)
            .with(bucket: "bucket", key: "path/to/dataset.csv")
            .and_return(response)
        end

        it "parses the uncompressed object" do
          result = described_class.read(s3_config)

          expect(s3_client_double).to have_received(:get_object).with(bucket: "bucket", key: "path/to/dataset.csv")
          expect(result).to eq(expected)
        end
      end
    end

    context "when dataset_path is S3 and the AWS SDK constants are not loaded" do
      let(:s3_config) do
        instance_double(Ltr::ConfigLoader, modelling_dataset_path: "s3://bucket/path/to/dataset.csv", doc_id_field: "doc_id")
      end
      let(:s3_client) { double("custom S3 client") }

      before do
        hide_const("Aws")
        allow(Ltr.config).to receive(:s3_client).and_return(s3_client)
        allow(s3_client).to receive(:get_object).and_raise(IOError, "connection reset")
      end

      it "raises the client's own error, not a NameError" do
        expect { described_class.read(s3_config) }.to raise_error(IOError, "connection reset")
      end
    end

    describe "column typing" do
      it "reads whole-number columns as integers" do
        result = read("qid\n7\n8\n")

        expect(result["qid"].to_numo).to be_a(Numo::Int64)
        expect(result["qid"].to_a).to eq([7, 8])
      end

      it "reads columns holding a fractional value as floats" do
        result = read("a,b\n1.5,1e3\n2,4.25\n")

        expect(result["a"].to_numo).to be_a(Numo::DFloat)
        expect(result["b"].to_numo).to be_a(Numo::DFloat)
        expect(result["a"].to_a).to eq([1.5, 2.0])
        expect(result["b"].to_a).to eq([1000.0, 4.25])
      end

      it "types by token, so whole numbers written as floats read as floats" do
        result = read("a\n1.0\n2e3\n")

        expect(result["a"].to_numo).to be_a(Numo::DFloat)
        expect(result["a"].to_a).to eq([1.0, 2000.0])
      end

      it "keeps integers a Float cannot hold exactly" do
        result = read("a\n9007199254740993\n9000000000000000001\n")

        expect(result["a"].to_a).to eq([9007199254740993, 9000000000000000001])
      end

      it "widens a column holding an integer too large for Int64" do
        result = read("a\n1\n9223372036854775808\n")

        expect(result["a"].to_numo).to be_a(Numo::DFloat)
        expect(result["a"].to_a).to eq([1.0, 9.223372036854776e18])
      end

      it "widens a column holding an integer below the Int64 minimum" do
        result = read("a\n-99999999999999999999\n")

        expect(result["a"].to_numo).to be_a(Numo::DFloat)
        expect(result["a"].to_a).to eq([-1e20])
      end

      it "does not read an integer prefix out of a value typed as a float" do
        result = read("a\n9e18\n")

        expect(result["a"].to_numo).to be_a(Numo::DFloat)
        expect(result["a"].to_a).to eq([9e18])
      end

      it "does not read a zero-padded value as octal" do
        result = read("a\n010\n")

        expect(result["a"].to_a).to eq([10])
      end

      it "reads hex and underscore forms as strings, not numbers" do
        result = read("a,b\n0x1A,1_000\n12,5\n")

        expect(result["a"].to_a).to eq(%w[0x1A 12])
        expect(result["b"].to_a).to eq(%w[1_000 5])
      end

      it "reads space-padded numbers as numbers" do
        result = read("a,b\n 3,4 \n5, 6\n")

        expect(result["a"].to_a).to eq([3, 5])
        expect(result["b"].to_a).to eq([4, 6])
      end

      it "reads non-numeric columns as strings" do
        result = read("name\nalpha\nbeta\n")

        expect(result["name"].to_numo).to be_a(Numo::RObject)
        expect(result["name"].to_a).to eq(%w[alpha beta])
      end

      it "converts NaN markers and blank fields to Float::NAN" do
        result = read("score,name\n1.5,a\nNaN,b\n,c\n")

        expect(result["score"].to_numo).to be_a(Numo::DFloat)
        expect(result["score"].to_a.first).to eq(1.5)
        expect(result["score"].to_a.drop(1).map(&:nan?)).to eq([true, true])
      end

      it "widens an otherwise-integral column to float when a value is missing" do
        result = read("count,name\n1,a\n,b\n3,c\n")

        expect(result["count"].to_numo).to be_a(Numo::DFloat)
        expect(result["count"].to_a.values_at(0, 2)).to eq([1.0, 3.0])
        expect(result["count"].to_a[1].nan?).to be(true)
      end

      [["prefixed", "p01-23"], ["all-digit", "10234"], ["zero-padded", "00123"], ["UUID", "3f2b8c1e-9d4a-4e6b-8a57-1c2d3e4f5a6b"]].each do |style, id|
        it "reads #{style} doc ids as text" do
          result = read("qid,doc_id,price\n1,#{id},2\n2,#{id},3\n")

          expect(result["doc_id"].to_numo).to be_a(Numo::RObject)
          expect(result["doc_id"].to_a).to eq([id, id])
        end
      end

      it "still reads other all-digit columns as integers" do
        result = read("qid,doc_id\n1,00123\n2,00456\n")

        expect(result["qid"].to_a).to eq([1, 2])
      end

      it "leaves NaN markers untouched in a column that is not numeric" do
        result = read("mixed\nNaN\nalpha\n")

        expect(result["mixed"].to_a).to eq(%w[NaN alpha])
      end
    end

    describe "record splitting" do
      it "keeps newlines inside quoted fields" do
        result = read("qid,name\n1,\"beta\ngamma\"\n2,delta\n")

        expect(result["name"].to_a).to eq(["beta\ngamma", "delta"])
        expect(result["qid"].to_a).to eq([1, 2])
      end

      it "skips blank lines" do
        result = read("qid\n1\n\n\n2\n")

        expect(result["qid"].to_a).to eq([1, 2])
      end

      it "handles CRLF line endings" do
        result = read("qid,name\r\n1,alpha\r\n")

        expect(result["qid"].to_a).to eq([1])
        expect(result["name"].to_a).to eq(["alpha"])
      end

      it "fills missing trailing fields with NaN" do
        result = read("qid,score\n1,0.5\n2\n")

        expect(result["score"].to_a.last.nan?).to be(true)
      end
    end

    describe "reading past the sniffed rows" do
      before do
        stub_const("#{described_class}::TYPE_SNIFF_ROWS", 2)
      end

      it "reads every row exactly once across the sniff boundary" do
        result = read("qid\n#{(1..10).to_a.join("\n")}\n")

        expect(result["qid"].to_a).to eq((1..10).to_a)
      end
    end

    describe "type violations beyond the sniffed rows" do
      before do
        stub_const("#{described_class}::TYPE_SNIFF_ROWS", 1)
      end

      it "raises naming the column, row and value" do
        expect { read("qid,score\n1,0.5\n2,oops\n") }
          .to raise_error(Ltr::InvalidDatasetError, /"score".*row 2 holds "oops"/)
      end

      it "raises for a hex value after the sniffed rows" do
        expect { read("a\n1\n0x1A\n") }
          .to raise_error(Ltr::InvalidDatasetError, /"a".*row 2 holds "0x1A"/)
      end

      it "raises for an underscore value after the sniffed rows" do
        expect { read("a\n1\n1_000\n") }
          .to raise_error(Ltr::InvalidDatasetError, /"a".*row 2 holds "1_000"/)
      end

      it "still reads a space-padded number after the sniffed rows" do
        result = read("a\n1\n 3\n")

        expect(result["a"].to_a).to eq([1, 3])
      end
    end

    describe "degenerate files" do
      it "raises when the file is empty" do
        expect { read("") }.to raise_error(Ltr::InvalidDatasetError, /no header row/)
      end

      it "returns an empty frame when the file is header-only" do
        result = read("qid,name\n")

        expect(result.size).to eq(0)
        expect(result.keys).to eq(%w[qid name])
      end
    end
  end

  describe ".standardize_nans" do
    context "when dataframe contains various NaN representations" do
      let(:sample_data) do
        [
          { col1: 1.0, col2: "NaN", col3: "valid_string", col4: nil },
        ]
      end
      let(:input_dataframe) { Rover::DataFrame.new(sample_data) }

      it "converts alls versions of NaN to nil, leaves other values unchanged" do
        result = described_class.standardize_nans(input_dataframe)

        expect(result[:col1][0]).to eq(1.0)
        expect(result[:col2][0].nan?).to be(true)
        expect(result[:col3][0]).to eq("valid_string")
        expect(result[:col4][0].nan?).to be(true)
      end

      it "returns a Rover::DataFrame" do
        result = described_class.standardize_nans(input_dataframe)

        expect(result).to be_a(Rover::DataFrame)
        expect(result).to equal(input_dataframe)
      end
    end

    context "when dataframe is empty" do
      let(:empty_dataframe) { Rover::DataFrame.new([]) }

      it "returns an empty dataframe" do
        result = described_class.standardize_nans(empty_dataframe)

        expect(result).to be_a(Rover::DataFrame)
        expect(result.size).to eq(0)
      end
    end
  end
end
