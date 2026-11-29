# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2022, by Anton Sozontov.

require "async/runner"
require "tempfile"
require "tmpdir"
require_relative ".support"

# Runs a reduced, deterministic copy of examples/batches.rb through the real executable.
describe "async-runner executable" do
  include Async::Runner::TestSupport

  let(:script) {File.expand_path(".batches.rb", __dir__)}

  def lines_for(output, id)
    output.lines.map(&:chomp).select {|line| line.start_with?("instance #{id} ")}
  end

  def expect_batches_output(output, count)
    lines = output.lines.map(&:chomp)

    # setup and teardown run exactly once, in the parent: first and last.
    expect(lines.first).to be == "setup instances=#{count}"
    expect(lines.last).to be == "teardown \u{1F973}"
    expect(lines.count("teardown \u{1F973}")).to be == 1

    items = []
    count.times do |id|
      mine = lines_for(output, id)
      # each_task only schedules the tasks, so where the handled failure falls among the item lines depends
      # on scheduling; but the barrier makes the clean-up block run after all of them.
      item_lines = mine.grep(/ item \d+\z/)
      expect(item_lines.size).to be == 2
      expect(mine.count("instance #{id} handled deterministic failure \u{1F4A3}")).to be == 1
      expect(mine.last).to be == "instance #{id} cleanup \u{1F9F9}"
      items.concat(item_lines.map {|line| line[/\d+\z/].to_i})
    end

    # Every item was processed exactly once across all instances.
    expect(items.sort).to be == (0...(count * 2)).to_a
  end

  it "runs the batches job with forked instances" do
    output, status = run_exe("-n", "2", "--forked", "-f", script)
    expect(status.success?).to be == true
    expect_batches_output(output, 2)
  end

  it "runs the batches job with threaded instances" do
    output, status = run_exe("-n", "3", "--threaded", "-f", script)
    expect(status.success?).to be == true
    expect_batches_output(output, 3)
  end

  it "runs the batches job with hybrid instances" do
    output, status = run_exe("-n", "4", "--hybrid", "--forks", "2", "--threads", "2", "-f", script)
    expect(status.success?).to be == true
    expect_batches_output(output, 4)
  end

  it "respects --jobs while running the batches job" do
    output, status = run_exe("-n", "1", "--threaded", "--jobs", "1", "-f", script)
    expect(status.success?).to be == true
    expect_batches_output(output, 1)
  end

  with "a missing or unreadable file" do
    def expect_usage_and_failure(*arguments)
      output, status = run_exe(*arguments)
      expect(status.exitstatus).to be == 1
      expect(output).to be =~ /\[-f\/--file <file>\]/
    end

    it "prints usage and exits with status 1 without a file" do
      expect_usage_and_failure
    end

    it "prints usage and exits with status 1 when -f has no value" do
      expect_usage_and_failure("-f")
    end

    it "prints usage and exits with status 1 for a file that does not exist" do
      expect_usage_and_failure("-f", File.join(Dir.tmpdir, "async-runner-missing-#{Process.pid}.rb"))
    end

    it "prints usage and exits with status 1 for an unreadable file" do
      Tempfile.create(["unreadable", ".rb"]) do |file|
        file.close
        File.chmod(0o000, file.path)
        # Running as root: permissions are not enforced, so there is nothing to test.
        expect_usage_and_failure("-f", file.path) unless File.readable?(file.path)
      end
    end
  end

  with "--help" do
    it "prints usage and exits successfully" do
      ["-h", "--help"].each do |flag|
        output, status = run_exe(flag)
        expect(status.success?).to be == true
        expect(output).to be =~ /\[-f\/--file <file>\]/
      end
    end
  end
end
