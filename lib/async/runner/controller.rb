# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2022, by Anton Sozontov.

require 'async/container/controller'

module Async
  module Runner
    class Controller < Async::Container::Controller
      # Runs the job until it finishes or is stopped.
      # @returns [Boolean] false if any instance failed (crashed with an unhandled exception), true otherwise.
      def self.run(command)
        controller = new(command)
        controller.run
        !controller.failed?
      end

      def initialize(command)
        @command = command
        @failed = false
        super()
      end

      # Whether any instance failed (crashed with an unhandled exception) and was not restarted.
      # Graceful shutdown (SIGINT/SIGTERM) is not a failure.
      def failed?
        @failed
      end

      def create_container
        container = @command.container_class.new
        # Forked and hybrid instances are separate processes that would outlive a controller killed without cleanup.
        container.extend(Lifeline) if container.is_a?(Async::Container::Forked)
        container
      end

      def create_job
        @command.job_class.new(@command.file, **@command.options)
      end

      # Mixed into a forked (or hybrid) container: ties the life of the instance processes to the controller's.
      #
      # If the controller dies without cleaning up (SIGKILL, a crash, a broken stdout/stderr, ...) its instances
      # would be re-parented to PID 1 and keep running unsupervised. To notice this every instance holds the
      # read end of a pipe whose only write end is held by the controller; when the controller exits the kernel
      # closes it and the read returns EOF. The instance then stops exactly as if it had been sent SIGTERM (so
      # `rescue_from` handlers and `ensure` blocks run and in-flight tasks get time to finish), and, as the
      # controller itself would do, is killed if it has not exited after the graceful timeout.
      #
      # This costs a blocked thread and no polling. (async-container's own notification pipe cannot be used for
      # this: it only carries messages from the instance to the controller, and an instance can not see that the
      # read end was closed without writing to it.)
      module Lifeline
        GRACEFUL_TIMEOUT = Async::Container::DEFAULT_GRACEFUL_TIMEOUT

        def spawn(*arguments, **options, &block)
          reader, writer = (@lifeline ||= IO.pipe)

          super(*arguments, **options) do |instance|
            writer.close
            Lifeline.watch(reader)
            block.call(instance)
          end
        end

        # Close the controller's end once the instances have stopped.
        def stop(*)
          super
        ensure
          if @lifeline
            @lifeline.each {|io| io.close unless io.closed?}
            @lifeline = nil
          end
        end

        # Runs in the instance process: start a thread that waits for the controller to go away.
        def self.watch(reader)
          Thread.new do
            reader.read # Nothing is ever written, so this only returns at EOF: the controller is gone.
            Process.kill(:TERM, Process.pid)
            sleep(GRACEFUL_TIMEOUT)
            Process.kill(:KILL, Process.pid)
          rescue IOError, SystemCallError
            # Closed while shutting down.
          end.tap {|thread| thread.report_on_exception = false}
        end
      end

      # Mixed into a Hybrid container instance: remembers which fork each spawned child is, so that
      # instances can derive a globally unique job_id (fork index * threads + thread index).
      module ForkIndexing
        def spawn(*arguments, **options, &block)
          index = @fork_index = (@fork_index || -1) + 1

          super(*arguments, **options) do |instance|
            Controller.fork_index = index
            block.call(instance)
          end
        end
      end

      # Set (in the forked child only) by {ForkIndexing}.
      class << self
        attr_accessor :fork_index

        # Next thread slot within the current process (hybrid containers).
        def next_thread_index
          (@thread_mutex ||= Mutex.new).synchronize do
            @thread_counter = (@thread_counter || -1) + 1
          end
        end
      end

      def setup(container)
        # Parent-level job: runs setup/teardown once. Every instance gets its own copy
        # (see Job#for_instance), so instances never share a job_id.
        @job = create_job
        @job.run_setup

        options = {name: @command.file, **@command.container_options}

        if container.is_a?(Async::Container::Hybrid)
          setup_hybrid(container, options)
        else
          # async-container does not pass an instance id to the block, so assign one per spawned instance here.
          count = options.delete(:count) || Async::Container.processor_count
          count.times {|id| container.spawn(**options) {|instance| run_instance(instance, id)}}
        end
      end

      # Hybrid#run gives no per-instance index, so work out forks/threads exactly as Hybrid does (making
      # them explicit), and derive job_id = fork_index * threads + thread_index (0-based, unique).
      # Note: with `--restart`, a restarted thread takes the next slot modulo `threads`, so after a
      # thread crash its job_id is not guaranteed to match the one it replaced.
      def setup_hybrid(container, options)
        processor_count = Async::Container.processor_count
        count = options[:count] || processor_count ** 2
        forks = options[:forks] || [processor_count, count].min
        threads = options[:threads] || (count / forks).ceil
        options = options.merge(count: count, forks: forks, threads: threads)

        container.extend(ForkIndexing)
        container.run(**options) do |instance|
          id = Controller.fork_index * threads + Controller.next_thread_index % threads
          run_instance(instance, id)
        end
      end

      # Teardown used to run right after `container.wait` inside #setup, but newer async-container
      # calls #setup from #start/#restart and must not block there, so run it when the container stops.
      #
      # `Controller#run` calls this from an `ensure` (with `graceful = false`) when the controller dies of an
      # unexpected error. Two things are different here compared to async-container:
      # - the instances get the graceful shutdown (as for SIGTERM) instead of an immediate SIGKILL, so their
      #   cleanup runs;
      # - a failure to *log* (stdout/stderr closed, e.g. `async-runner ... | head`) is not allowed to abort
      #   the stop, which logs before it touches the instances and used to leave them running.
      def stop(graceful = @graceful_stop)
        graceful = true if graceful == false && unexpected_error?($!)

        record_failures
        begin
          super(graceful)
        rescue Errno::EPIPE, IOError
          # The logger could not write. Retry without logging; the container did not get to stop anything.
          level = Console.logger.level
          begin
            Console.logger.off!
            super(graceful)
          ensure
            Console.logger.level = level
          end
        end
        @job&.run_teardown
        @job = nil
      end

      # With `--restart` crashed instances are retried, so they are not reported as a failed run.
      def record_failures
        return unless @container && !@command.options[:restart]

        if @container.statistics.failed?
          @failed = true
          Console.error(self, "#{@container.statistics.failures} instance(s) failed")
        end
      end

      # Whether the error that is propagating out of the run loop (if any) is something other than the
      # signals async-container turns into a deliberate stop.
      private def unexpected_error?(error)
        error && !error.is_a?(Interrupt) && !error.is_a?(Async::Container::Terminate) && !error.is_a?(Async::Container::Restart)
      end

      def run_instance(instance, id)
        job = @job.for_instance(id)
        instance.ready!
        Sync do
          job.execute
        end
      rescue Interrupt, Async::Container::Terminate => e
        # Graceful shutdown signals: run rescue_from handlers; re-raised (and so left to the
        # container to deal with) if the script has no matching handler.
        job.handle_exception(e)
      end
    end
  end
end
