# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2022, by Anton Sozontov.

require "async/runner"
require "tmpdir"
require_relative ".support"

# When the controller disappears without running any cleanup (SIGKILL, a broken stdout/stderr, ...), its
# instances must not keep running unsupervised.
describe "orphaned instances" do
  include Async::Runner::TestSupport

  let(:script) {File.expand_path(".quiet.rb", __dir__)}

  def instance_pids(dir, count)
    wait_until(30, "#{count} instance(s) to start") do
      pids = Dir[File.join(dir, "pid.*")].map {|path| File.basename(path)[/\d+\z/].to_i}
      pids if pids.size == count
    end
  end

  # Starts the runner, yields it with the instance process ids, and always cleans up whatever is left.
  def with_instances(count, *arguments, env: {})
    pids = []
    Dir.mktmpdir("orphans") do |dir|
      with_exe(*arguments, "-f", script, env: {"PIDS_DIR" => dir}.merge(env)) do |exe|
        pids = instance_pids(dir, count)
        yield exe, pids, dir
      end
    ensure
      kill_processes(pids)
    end
  end

  def expect_instances_to_end(pids, timeout = 30)
    wait_until(timeout, "instances #{pids.inspect} to exit") {pids.none? {|pid| process_alive?(pid)}}
  end

  def expect_graceful(dir, pids)
    # Each instance went through the normal SIGTERM shutdown: its rescue_from handler ran.
    wait_until(30, "graceful markers") {Dir[File.join(dir, "graceful.*")].size >= pids.size}
    expect(Dir[File.join(dir, "graceful.*")].map {|path| File.basename(path)[/\d+\z/].to_i}.sort).to be == pids.sort
  end

  it "stops forked instances when the controller is killed with SIGKILL" do
    with_instances(2, "-n", "2", "--forked") do |exe, pids, dir|
      pids.each {|pid| expect(process_alive?(pid)).to be == true}
      exe.signal(:KILL)
      exe.wait(30)

      expect_instances_to_end(pids)
      expect_graceful(dir, pids)
    end
  end

  it "stops hybrid instances when the controller is killed with SIGKILL" do
    # 2 forks with 2 threads each: only the forks are processes.
    with_instances(2, "-n", "4", "--hybrid", "--forks", "2", "--threads", "2") do |exe, pids, dir|
      exe.signal(:KILL)
      exe.wait(30)

      expect_instances_to_end(pids)
      expect_graceful(dir, pids)
    end
  end

  it "stops quiet instances when the controller's output is closed (| head -1)" do
    with_instances(2, "-n", "2", "--forked", env: {"CONSOLE_LEVEL" => "info"}) do |exe, pids, dir|
      exe.close_output
      # Any log line now fails with EPIPE in the controller; a restart makes it log.
      exe.signal(:HUP)

      exe.wait(30)
      expect(exe.status.success?).to be == false
      expect_instances_to_end(pids)
      expect_graceful(dir, pids)
    end
  end
end
