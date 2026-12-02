# frozen_string_literal: true

# Defines the rake tasks that run the aggregate, optimize and train pipelines.

namespace :ltr do
  task :load_environment do
    Rake::Task[:environment].invoke if Rake::Task.task_defined?(:environment)
  end

  desc "Run the LTR dataset aggregation pipeline"
  task :aggregate, [:base_config, :override_config] => :load_environment do |_task, args|
    Ltr::PipelineTask.call(:aggregate, base_config_path: args[:base_config], override_config_path: args[:override_config])
  end

  desc "Run the LTR feature and hyperparameter optimization pipeline"
  task :optimize, [:base_config, :override_config] => :load_environment do |_task, args|
    Ltr::PipelineTask.call(:optimize, base_config_path: args[:base_config], override_config_path: args[:override_config])
  end

  desc "Run the LTR training pipeline and deploy when the gates pass"
  task :train, [:base_config, :override_config] => :load_environment do |_task, args|
    Ltr::PipelineTask.call(:train, base_config_path: args[:base_config], override_config_path: args[:override_config])
  end
end
