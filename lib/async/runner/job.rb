# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2022, by Anton Sozontov.

require 'console'
require 'async/barrier'
require 'async/semaphore'

module Async
  module Runner
    class Job
      # Instance-level logger exposed to job scripts (`include Console` no longer provides it in console >= 1.2x).
      def logger
        Console.logger
      end

      # Default maximum number of concurrent `async` tasks per job (same as the CLI's `--jobs` default).
      DEFAULT_JOBS = 1000

      attr_reader :options
      attr_accessor :job_id

      # @parameter file [String] path to the job script.
      # @raises [ArgumentError] if the script does not exist or is not a readable file.
      def initialize(file, **options)
        path = resolve_script(file)
        @options = {**options, jobs: options[:jobs] || DEFAULT_JOBS}
        @rescue_handlers = []
        @blocks = []
        build_concurrency
        # Ruby source is UTF-8 by default, independent of the locale (LANG=C would otherwise break emoji in scripts).
        instance_eval File.read(path, mode: "r:BOM|UTF-8"), path
      end

      # Create the per-instance job used by one container instance.
      #
      # The returned job is a shallow copy of this (parent-level) job: it shares the script's
      # blocks, handlers and the state captured by them (so values prepared in `setup` are
      # visible), but has its own `job_id`, barrier and semaphore. Blocks run with `self` bound
      # to the instance job, so `job_id`, `async`, `each_task`, `logger` ... refer to that instance.
      def for_instance(id)
        clone.tap {|instance_job| instance_job.job_id = id}
      end

      def initialize_copy(source)
        super
        @job_id = nil
        build_concurrency
      end

      def instances_count
        @options[:count]
      end

      def job
        self
      end

      def run(&block)
        @blocks << block
      end

      def execute
        @blocks.each do |block|
          with_exception_handler { instance_exec(job, &block) }
          @barrier.wait
        end
        @barrier.wait
      ensure
        # Only has an effect when leaving early (error/interrupt): don't leave tasks running.
        @barrier.stop
      end

      # Run the block as a concurrent task (bounded by `jobs`). Exceptions raised in the block are
      # routed through the `rescue_from` handlers; an unhandled one fails the task and is
      # re-raised from the barrier wait in {#execute}.
      def async
        @semaphore.async do
          with_exception_handler { yield }
        end
      end

      # Run the block for every item as a concurrent task. With `progress: true` a
      # `Console` progress indicator is advanced as each task finishes (also when it failed),
      # so it always reaches its total once all tasks are done.
      def each_task(array, subject="job #{job_id} progress", progress: false)
        progress_bar = logger.progress(subject, array.size) if progress

        array.each do |i|
          async do
            yield i
          ensure
            progress_bar&.increment
          end
        end
      end

      # Register the block to run once, before the instances start (DSL).
      def setup(&block)
        @setup_block = block
      end

      # Register the block to run once, after the instances have stopped (DSL).
      def teardown(&block)
        @teardown_block = block
      end

      # Invoke the registered setup block (if any).
      def run_setup
        @setup_block&.call self
      end

      # Invoke the registered teardown block (if any).
      def run_teardown
        @teardown_block&.call self
      end

      def self.to_s
        "Runner"
      end

      def rescue_from(klass, &block)
        @rescue_handlers << [klass, block]
      end

      # Run every matching `rescue_from` handler. Re-raises the exception if none matched.
      def handle_exception(exception)
        handled = false

        @rescue_handlers.each do |klass, block|
          next unless exception.is_a?(klass)

          handled = true
          instance_exec(exception, &block)
        end

        raise exception unless handled
      end

      def with_exception_handler
        yield
      rescue => e
        handle_exception e
      end

      private

      def build_concurrency
        @barrier = Async::Barrier.new
        @semaphore = Async::Semaphore.new(@options[:jobs], parent: @barrier)
      end

      def resolve_script(file)
        raise ArgumentError, "Job script path is required" if file.nil? || file.to_s.empty?
        raise ArgumentError, "Job script not found: #{file}" unless File.exist?(file)
        raise ArgumentError, "Job script is not a file: #{file}" unless File.file?(file)
        raise ArgumentError, "Job script is not readable: #{file}" unless File.readable?(file)

        File.realpath(file)
      end
    end
  end
end
