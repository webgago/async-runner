# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2022, by Anton Sozontov.

require "timeout"

module Async
  module Runner
    # Helpers shared by the process-level tests.
    module TestSupport
      EXE = File.expand_path("../../../exe/async-runner", __dir__)

      # Poll until the block returns a truthy value, raising if it does not within the timeout.
      def wait_until(timeout = 10, description = "condition")
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
        until (result = yield)
          if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
            raise ::Timeout::Error, "timed out after #{timeout}s waiting for #{description}"
          end
          sleep 0.02
        end
        result
      end

      def read_lines(path)
        File.exist?(path) ? File.read(path, mode: "r:UTF-8").split("\n") : []
      end

      # A spawned `async-runner run ...` process. Output is collected in the background so the pipe never fills up.
      class Exe
        attr_reader :pid, :status

        def initialize(arguments, env)
          @reader, writer = IO.pipe
          reader = @reader
          environment = {"LANG" => "en_US.UTF-8", "LC_ALL" => "en_US.UTF-8", "CONSOLE_LEVEL" => "fatal"}.merge(env)
          # Own process group, so that a stuck run can be killed together with its forked children.
          @pid = Process.spawn(environment, RbConfig.ruby, "-E", "UTF-8:UTF-8", EXE, "run", *arguments, out: writer, err: [:child, :out], pgroup: true)
          writer.close
          @output = +""
          @collector = Thread.new do
            @output << reader.read.to_s.force_encoding(Encoding::UTF_8)
          rescue IOError
            # #close_output
          ensure
            reader.close unless reader.closed?
          end
          @status = nil
        end

        def output
          @output.dup
        end

        # Close the read end of the output pipe, like `async-runner ... | head -1` does once head has exited:
        # the next write by the process fails with EPIPE.
        def close_output
          @reader.close unless @reader.closed?
          @collector.join(5)
        end

        def signal(name)
          Process.kill(name, @pid)
        end

        # Wait for the process to exit; raises (leaving the cleanup to #reap) if it takes longer than the timeout.
        def wait(timeout)
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
          until @status = Process.wait2(@pid, Process::WNOHANG)&.last
            if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
              raise ::Timeout::Error, "async-runner did not exit within #{timeout}s; output so far: #{output}"
            end
            sleep 0.02
          end
          @collector.join(5)
          @status
        end

        # Always leaves the process (group) dead and reaped.
        def reap
          return if @status
          begin
            Process.kill(:TERM, @pid)
            wait(15)
          rescue ::Timeout::Error, Errno::ESRCH
          end
          unless @status
            begin
              Process.kill(:KILL, -@pid)
            rescue Errno::ESRCH, Errno::EPERM
            end
            begin
              Process.wait(@pid)
            rescue Errno::ECHILD
            end
          end
          @collector.join(5)
        end
      end

      # Whether a process with this id exists.
      def process_alive?(pid)
        Process.kill(0, pid)
        true
      rescue Errno::ESRCH
        false
      end

      # Last-resort cleanup of processes a test started (e.g. instances orphaned by a failing test).
      def kill_processes(pids)
        pids.each do |pid|
          begin
            Process.kill(:KILL, pid)
          rescue Errno::ESRCH, Errno::EPERM
          end
        end
      end

      # Spawn the real executable, yield it, and always reap it afterwards.
      def with_exe(*arguments, env: {})
        exe = Exe.new(arguments, env)
        yield exe
      ensure
        exe&.reap
      end

      # Run the real executable to completion and return [output, status]; killed after the timeout.
      def run_exe(*arguments, env: {}, timeout: 60)
        with_exe(*arguments, env: env) do |exe|
          status = exe.wait(timeout)
          [exe.output, status]
        end
      end
    end
  end
end
