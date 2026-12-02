# frozen_string_literal: true

require "spec_helper"

RSpec.describe "MarkdownFileLinks" do
  before(:context) do
    skip "the yard gem is not in this bundle" unless Gem.loaded_specs.key?("yard")

    require "yard"
    load File.expand_path("../../yard/markdown_file_links.rb", __dir__)
  end

  let(:logger) { instance_double(Logger, warn: nil) }
  let(:current_file) { YARD::CodeObjects::ExtraFileObject.new("docs/a.md", "# Intro\n") }
  let(:other_file) { YARD::CodeObjects::ExtraFileObject.new("docs/other.md", "# My Heading\n## Second *part*\n") }
  let(:root_file) { YARD::CodeObjects::ExtraFileObject.new("README.md", "# Readme\n") }
  let(:all_files) { [current_file, other_file, root_file] }

  let(:page_class) do
    base = Class.new do
      def resolve_links(text)
        text
      end
    end

    Class.new(base) do
      include MarkdownFileLinks

      attr_reader :options, :log

      def initialize(file, files, log)
        super()
        @file = file
        @options = Struct.new(:files).new(files)
        @log = log
      end

      def url_for_file(file, anchor = nil)
        ["file/#{file.filename}.html", anchor].compact.join("#")
      end
    end
  end

  def resolve(html, file: current_file)
    page_class.new(file, all_files, logger).resolve_links(html)
  end

  it "points a relative .md link at the page of the file it names" do
    expect(resolve(%(<a href="other.md">x</a>))).to eq(%(<a href="file/docs/other.md.html">x</a>))
  end

  it "resolves .. segments against the folder of the current file" do
    expect(resolve(%(<a href="../README.md">x</a>))).to eq(%(<a href="file/README.md.html">x</a>))
  end

  it "resolves against the project root when the page is not a file page" do
    expect(resolve(%(<a href="README.md">x</a>), file: nil)).to eq(%(<a href="file/README.md.html">x</a>))
  end

  it "turns a heading anchor into the heading id of the target file" do
    expect(resolve(%(<a href="other.md#my-heading">x</a>))).to eq(%(<a href="file/docs/other.md.html#My_Heading">x</a>))
  end

  it "builds the heading id from a heading that has punctuation" do
    expect(resolve(%(<a href="other.md#second-part">x</a>))).to eq(%(<a href="file/docs/other.md.html#Second__part_">x</a>))
  end

  it "keeps an anchor that matches no heading in the target file" do
    expect(resolve(%(<a href="other.md#no-such-heading">x</a>))).to eq(%(<a href="file/docs/other.md.html#no-such-heading">x</a>))
  end

  it "rewrites a same-page anchor to the heading id" do
    expect(resolve(%(<a href="#intro">x</a>))).to eq(%(<a href="#Intro">x</a>))
  end

  it "leaves a same-page anchor with no matching heading alone" do
    expect(resolve(%(<a href="#nowhere">x</a>))).to eq(%(<a href="#nowhere">x</a>))
  end

  it "leaves absolute, scheme and root-relative links alone" do
    html = %(<a href="https://example.com/other.md">a</a><a href="mailto:me@example.com">b</a><a href="/other.md">c</a>)

    expect(resolve(html)).to eq(html)
  end

  it "warns and keeps the link when the target file is not in the project" do
    html = %(<a href="missing.md">x</a>)

    expect(resolve(html)).to eq(html)
    expect(logger).to have_received(:warn).with(%(Cannot find docs/missing.md for link href="missing.md"))
  end
end
