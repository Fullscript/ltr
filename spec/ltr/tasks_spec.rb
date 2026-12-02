# frozen_string_literal: true

require "spec_helper"
require "rake"

RSpec.describe "ltr rake tasks" do
  let(:rake) { Rake::Application.new }

  around do |example|
    original = Rake.application
    Rake.application = rake
    example.run
  ensure
    Rake.application = original
  end

  before do
    load "ltr/tasks/ltr.rake"
    allow(Ltr::PipelineTask).to receive(:call)
  end

  %w[aggregate optimize train].each do |name|
    describe "ltr:#{name}" do
      let(:task) { rake["ltr:#{name}"] }

      it "passes both paths to the pipeline task" do
        task.invoke("config/ltr/base.yml", "config/ltr/catalog.yml")

        expect(Ltr::PipelineTask).to have_received(:call)
          .with(name.to_sym, base_config_path: "config/ltr/base.yml", override_config_path: "config/ltr/catalog.yml")
      end

      it "passes nil for missing paths" do
        task.invoke

        expect(Ltr::PipelineTask).to have_received(:call)
          .with(name.to_sym, base_config_path: nil, override_config_path: nil)
      end

      it "loads the host environment first when an :environment task exists" do
        environment_loaded = false
        rake.define_task(Rake::Task, :environment) { environment_loaded = true }
        allow(Ltr::PipelineTask).to receive(:call) { expect(environment_loaded).to be(true) }

        task.invoke

        expect(Ltr::PipelineTask).to have_received(:call)
      end
    end
  end
end
