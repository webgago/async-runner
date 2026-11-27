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
        @command.container_class.new
      end

      def create_job
        @command.job_class.new(@command.file, **@command.options)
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
      def stop(*)
        record_failures
        super
        @job&.run_teardown
        @job = nil
      end

      # With `--restart` crashed instances are retried, so they are not reported as a failed run.
      def record_failures
        return unless @container && !@command.options[:restart]

        if @container.statistics.failed?
          Console.error(self, "#{@container.statistics.failures} instance(s) failed")
          @failed = true
        end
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
