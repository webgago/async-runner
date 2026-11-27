# frozen_string_literal: true

require "async/runner/controller"
require "async/runner/commands/run"
require "tempfile"
require_relative ".support"

describe Async::Runner::Controller do
  include Async::Runner::TestSupport

  let(:controller_path) {File.expand_path(".dots.rb", __dir__)}
  let(:command) { Async::Runner::Commands::Run["-n", "1", "--threaded", "-f", controller_path] }
  let(:controller) {subject.new(command)}

  with '#start' do
    it "can start up a container" do
      expect(controller).to receive(:setup)

      # The (in-process) threaded instance runs .dots.rb, whose Interrupt handler writes to $stdout on stop.
      original_stdout = $stdout
      $stdout = StringIO.new
      begin
        controller.start

        expect(controller).to be(:running?)
        expect(controller.container).not.to be_nil

        controller.stop
      ensure
        $stdout = original_stdout
      end

      expect(controller).not.to be(:running?)
      expect(controller.container).to be_nil
    end

    it "can spawn a reactor" do
      def controller.setup(container)
        container.async do |task|
          task.sleep 1
        end
      end

      controller.start

      statistics = controller.container.statistics

      expect(statistics.spawns).to be == 1

      controller.stop
    end

    it "propagates exceptions" do
      def controller.setup(container)
        raise "Boom!"
      end

      expect do
        controller.run
      end.to raise_exception(Async::Container::SetupError)
    end
  end

  with 'job_id' do
    def collect_job_ids(argv, expected)
      require "tempfile"
      file = Tempfile.new("job_ids")
      ENV["JOB_IDS_FILE"] = file.path
      command = Async::Runner::Commands::Run[*argv, "-f", File.expand_path(".job_ids.rb", __dir__)]
      controller = subject.new(command)
      controller.start

      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
      ids = []
      while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
        ids = File.read(file.path).split("\n")
        break if ids.size >= expected
        sleep 0.05
      end
      controller.stop
      ids
    ensure
      ENV.delete("JOB_IDS_FILE")
      file&.unlink
    end

    it "gives each threaded instance a distinct job_id" do
      ids = collect_job_ids(["-n", "3", "--threaded"], 3)
      expect(ids.sort).to be == %w[0 1 2]
    end

    it "gives each forked instance a distinct job_id" do
      ids = collect_job_ids(["-n", "3", "--forked"], 3)
      expect(ids.sort).to be == %w[0 1 2]
    end

    it "gives each hybrid instance a distinct job_id" do
      ids = collect_job_ids(["-n", "4", "--hybrid", "--forks", "2", "--threads", "2"], 4)
      expect(ids.sort).to be == %w[0 1 2 3]
    end
  end

  with 'unhandled exceptions' do
    it "does not hide crashes in the run block" do
      command = Async::Runner::Commands::Run["-n", "1", "--threaded", "-f", File.expand_path(".unhandled.rb", __dir__)]
      controller = subject.new(command)
      controller.start
      controller.container.wait
      expect(controller.container.statistics.failures).to be == 1
      controller.stop
    end

    it "shuts down cleanly on SIGINT when the script has no Interrupt handler" do
      read, write = IO.pipe
      pid = Process.spawn("exe/async-runner", "run", "--count", "1", "--forked", "--file", File.expand_path(".no_handlers.rb", __dir__), out: write)
      write.close
      expect(read.read(1)).to be == '.'
      Process.kill(:INT, pid)
      _, status = Process.wait2(pid)
      expect(status.success?).to be == true
    ensure
      read&.close
    end
  end

  with 'lifecycle' do
    def with_lifecycle_controller(argv = ["-n", "1", "--threaded"])
      file = Tempfile.new("lifecycle")
      ENV["LIFECYCLE_FILE"] = file.path
      command = Async::Runner::Commands::Run[*argv, "-f", File.expand_path(".lifecycle.rb", __dir__)]
      yield subject.new(command), file.path
    ensure
      ENV.delete("LIFECYCLE_FILE")
      file&.unlink
    end

    it "runs setup once, then teardown once when stopped" do
      with_lifecycle_controller do |controller, path|
        controller.start
        wait_until(10, "instance to run") {read_lines(path).include?("run")}
        expect(read_lines(path)).to be == %w[setup run]

        controller.stop
        expect(read_lines(path)).to be == %w[setup run teardown]
      end
    end

    it "runs teardown in the parent also for forked instances" do
      with_lifecycle_controller(["-n", "2", "--forked"]) do |controller, path|
        controller.start
        wait_until(10, "instances to run") {read_lines(path).count("run") == 2}
        controller.stop

        # setup/teardown run once in the parent, not once per instance.
        expect(read_lines(path).count("setup")).to be == 1
        expect(read_lines(path).count("teardown")).to be == 1
        expect(read_lines(path).last).to be == "teardown"
      end
    end

    it "does not run teardown on restart (as of the current implementation)" do
      with_lifecycle_controller do |controller, path|
        controller.start
        wait_until(10, "instance to run") {read_lines(path).count("run") == 1}

        # What SIGHUP does: the container is replaced and #setup runs again with a fresh job ...
        controller.restart
        wait_until(10, "instance to run again") {read_lines(path).count("run") == 2}

        # ... but the old job's teardown is not called.
        expect(read_lines(path)).to be == %w[setup run setup run]

        controller.stop
        # Only the latest job is torn down, once.
        expect(read_lines(path)).to be == %w[setup run setup run teardown]
      end
    end

    it "does not fail when stopped without having been started" do
      with_lifecycle_controller do |controller, path|
        controller.stop
        expect(read_lines(path)).to be == []
      end
    end
  end

  with 'failing instances' do
    def crash_controller(argv)
      file = Tempfile.new("crashes")
      ENV["CRASH_FILE"] = file.path
      command = Async::Runner::Commands::Run[*argv, "-f", File.expand_path(".crashing.rb", __dir__)]
      yield subject.new(command), file.path
    ensure
      ENV.delete("CRASH_FILE")
      file&.unlink
    end

    it "counts an unhandled exception in a forked instance as a failure" do
      crash_controller(["-n", "1", "--forked"]) do |controller, path|
        controller.start
        ::Timeout.timeout(10) {controller.container.wait}
        expect(controller.container.statistics.failures).to be == 1
        expect(read_lines(path)).to be == ["start"]
        controller.stop
      end
    end

    it "does not restart a crashing instance by default" do
      crash_controller(["-n", "1", "--threaded"]) do |controller, path|
        controller.start
        ::Timeout.timeout(10) {controller.container.wait}
        controller.stop
        expect(read_lines(path)).to be == ["start"]
        expect(controller.container).to be_nil
      end
    end

    # Children are only supervised (and so restarted) while the container is being waited on, which is
    # what `Controller#run` does; so exercise --restart through the real executable.
    def crash_exe(mode, *extra)
      file = Tempfile.new("crashes")
      with_exe("-n", "1", "--#{mode}", *extra, "-f", File.expand_path(".crashing.rb", __dir__), env: {"CRASH_FILE" => file.path}) do |exe|
        yield exe, file.path
      end
    ensure
      file&.unlink
    end

    it "restarts a crashing threaded instance with --restart" do
      crash_exe("threaded", "--restart") do |exe, path|
        wait_until(15, "at least 3 starts") {read_lines(path).size >= 3}
        exe.signal(:INT)
        exe.wait(10)
      end
    end

    it "restarts a crashing forked instance with --restart" do
      crash_exe("forked", "--restart") do |exe, path|
        wait_until(15, "at least 3 starts") {read_lines(path).size >= 3}
        exe.signal(:INT)
        exe.wait(10)
      end
    end

    it "does not restart a crashing instance without --restart (the runner exits)" do
      crash_exe("threaded") do |exe, path|
        exe.wait(15)
        expect(read_lines(path)).to be == ["start"]
      end
    end
  end

  with 'signals' do
    let(:pipe) {IO.pipe}
    let(:input) {pipe.first}
    let(:output) {pipe.last}
    let(:pid) {@pid}

    def before
      @pid = Process.spawn("exe/async-runner", "run", "--count", "1", "--threaded", "--file", controller_path, out: output)
      output.close

      super
    end

    def after(error = nil)
      Process.kill(:TERM, @pid)
      Process.wait(@pid)

      super
    end

    it "restarts children when receiving SIGHUP" do
      expect(input.read(1)).to be == '.'

      Process.kill(:HUP, pid)

      expect(input.read(2)).to be == 'I.'
    end

    it "exits gracefully when receiving SIGINT" do
      expect(input.read(1)).to be == '.'

      Process.kill(:INT, pid)

      expect(input.read).to be == 'I'
    end

    it "exits gracefully when receiving SIGTERM" do
      expect(input.read(1)).to be == '.'

      Process.kill(:TERM, pid)

      # async-container (>= 0.17) handles SIGTERM exactly like SIGINT (graceful Interrupt),
      # so the job's Interrupt handler runs rather than the Terminate one.
      expect(input.read).to be == 'I'
    end
  end
end
