# frozen_string_literal: true

RSpec.describe Ltr::Train::EvalLogger do
  let(:log_io) { StringIO.new }
  let(:evals_log) { { "eval" => { "rmse" => [0.9, 0.7] } } }

  before { allow(Ltr.config).to receive(:logger).and_return(Logger.new(log_io)) }

  it "sends the gem's eval line to the logger" do
    described_class.new(1).after_iteration(nil, 0, evals_log)

    expect(log_io.string).to match(/\[0\]\teval-rmse:0\.70000\n\z/)
  end

  it "logs every round when the period is true" do
    callback = described_class.new(true)
    (0..2).each { |epoch| callback.after_iteration(nil, epoch, evals_log) }

    expect(log_io.string.scan("\teval-rmse:").length).to eq(3)
  end

  it "prints nothing to stdout" do
    expect { described_class.new(1).after_iteration(nil, 0, evals_log) }.not_to output.to_stdout
  end
end
