# frozen_string_literal: true

RSpec.shared_context "tmp_file_helper" do
  around do |example|
    tmp_current_directory do
      example.run
    end
  end

  def write_file(path, content = "")
    raise "File already exists: #{path}" if File.exist?(path)

    pathname = Pathname.new(path)
    FileUtils.mkdir_p(pathname.dirname)
    pathname.write(content)
  end

  private def tmp_current_directory
    prefix = [File.basename($0), Process.pid].join("-")
    tmpdir = Dir.mktmpdir(prefix)
    Dir.chdir(tmpdir) do
      yield
    ensure
      FileUtils.rm_rf(tmpdir)
    end
  end
end
