# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "open3"
require "tmpdir"

RSpec.describe "ltr.gemspec" do
  subject(:gemspec) do
    Dir.chdir(File.expand_path("../..", __dir__)) { Gem::Specification.load("ltr.gemspec") }
  end

  it "ships the LICENSE file" do
    expect(gemspec.files).to include("LICENSE")
  end

  it "points the release metadata URIs at the homepage repository" do
    expect(gemspec.metadata).to include(
      "source_code_uri" => "https://github.com/fullscript/ltr",
      "changelog_uri" => "https://github.com/fullscript/ltr/blob/main/CHANGELOG.md",
      "bug_tracker_uri" => "https://github.com/fullscript/ltr/issues",
      "documentation_uri" => "https://rubydoc.info/gems/ltr"
    )
  end

  it "is named ltr" do
    expect(gemspec.name).to eq("ltr")
  end

  it "ships lib/ltr.rb so Bundler can auto-require the gem" do
    expect(gemspec.files).to include("lib/ltr.rb")
  end

  it "defines Ltr and not LtrGem when required as ltr" do
    lib = File.expand_path("../../lib", __dir__)
    output = IO.popen([RbConfig.ruby, "-I", lib, "-e", 'require "ltr"; puts [defined?(Ltr), defined?(LtrGem).inspect].join(",")'], &:read)

    expect(output.strip).to eq("constant,nil")
  end

  it "allows pushes only to rubygems.org" do
    expect(gemspec.metadata).to include("allowed_push_host" => "https://rubygems.org")
  end

  describe "file list" do
    let(:root) { File.expand_path("../..", __dir__) }
    let(:tracked_package_files) do
      %w[
        lib/ltr.rb
        lib/ltr/support/version.rb
        lib/ltr/deploy/artifacts/code/inference.py
        docs/index.md
        scripts/seed_ubi.rb
        LICENSE
        README.md
        CHANGELOG.md
        ARCHITECTURE.md
      ]
    end
    let(:tracked_other_files) { %w[Gemfile spec/spec_helper.rb] }
    let(:untracked_files) do
      %w[
        lib/ltr/deploy/artifacts/code/__pycache__/inference.cpython-315.pyc
        lib/ltr.rb.orig
      ]
    end

    def write_file(dir, path, content = "# #{path}\n")
      full = File.join(dir, path)
      FileUtils.mkdir_p(File.dirname(full))
      File.write(full, content)
    end

    # Loads the real gemspec in a copy of the checkout, in its own Ruby process.
    # A copy keeps untracked files out of the repo, and a new process lets the
    # copy's `require_relative` load its own version file. The unbundled
    # environment keeps Bundler from loading the repo's gemspec first.
    def load_gemspec_in(dir, script, env: {})
      write_file(dir, "ltr.gemspec", File.read(File.join(root, "ltr.gemspec")))
      write_file(dir, "lib/ltr/support/version.rb", File.read(File.join(root, "lib/ltr/support/version.rb")))
      Bundler.with_unbundled_env { Open3.capture3(git_env_cleared.merge(env), RbConfig.ruby, "-e", script, chdir: dir) }
    end

    def commit_files(dir, paths)
      paths.each { |path| write_file(dir, path) }
      system(git_env_cleared, "git", "init", "--quiet", chdir: dir) || raise("git init failed")
      system(git_env_cleared, "git", "add", "--", ".", chdir: dir) || raise("git add failed")
    end

    # Variables a git hook sets. They send git to the caller's repo and index
    # instead of the fixture's.
    def git_env_cleared
      %w[
        GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY
        GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR GIT_PREFIX
      ].to_h { |name| [name, nil] }
    end

    around do |example|
      Dir.mktmpdir { |dir| (@dir = dir) && example.run }
    end

    it "lists exactly the tracked files under the package paths" do
      commit_files(@dir, tracked_package_files + tracked_other_files)
      untracked_files.each { |path| write_file(@dir, path) }

      out, err, status = load_gemspec_in(@dir, 'puts Gem::Specification.load("ltr.gemspec").files')

      expect([status.success?, err]).to eq([true, ""])
      expect(out.split("\n")).to match_array(tracked_package_files)
    end

    it "leaves untracked files out of spec.files" do
      commit_files(@dir, tracked_package_files)
      untracked_files.each { |path| write_file(@dir, path) }

      out, = load_gemspec_in(@dir, 'puts Gem::Specification.load("ltr.gemspec").files')

      expect(out.split("\n") & untracked_files).to be_empty
    end

    it "ignores the git variables a caller such as a git hook has set" do
      Dir.mktmpdir do |other|
        commit_files(other, %w[unrelated.txt])
        index = File.join(other, ".git", "index")
        index_before = File.binread(index)
        commit_files(@dir, tracked_package_files + tracked_other_files)

        out, err, status = load_gemspec_in(
          @dir,
          'puts Gem::Specification.load("ltr.gemspec").files',
          env: { "GIT_INDEX_FILE" => index, "GIT_DIR" => File.join(other, ".git") }
        )

        expect([status.success?, err]).to eq([true, ""])
        expect(out.split("\n")).to match_array(tracked_package_files)
        expect(File.binread(index)).to eq(index_before)
      end
    end

    it "raises when the directory is not a git checkout" do
      tracked_package_files.each { |path| write_file(@dir, path) }

      _, err, status = load_gemspec_in(@dir, 'load "ltr.gemspec"')

      expect([status.success?, err]).to match([false, /git ls-files failed/])
    end

    it "raises instead of building a gem with no files" do
      commit_files(@dir, tracked_other_files)

      _, err, status = load_gemspec_in(@dir, 'load "ltr.gemspec"')

      expect([status.success?, err]).to match([false, /no tracked files/])
    end
  end
end
