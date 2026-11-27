require 'async/container/controller'

module Async
	module Runner
		class Controller < Async::Container::Controller
			def self.run(command)
				new(command).run
			end

			def initialize(command)
				@command = command
				super()
			end

			def create_container
				@command.container_class.new
			end

			def create_job
				@command.job_class.new(@command.file, **@command.options)
			end

			def setup(container)
				@job = create_job
				@job.setup

				options = {name: @command.file, **@command.container_options}

				if container.is_a?(Async::Container::Hybrid)
					# Hybrid#run takes forks/threads and gives no stable per-instance index.
					container.run(**options) {|instance| run_instance(instance, nil)}
				else
					# async-container does not pass an instance id to the block, so assign one per spawned instance here.
					count = options.delete(:count) || Async::Container.processor_count
					count.times {|id| container.spawn(**options) {|instance| run_instance(instance, id)}}
				end
			end

			# Teardown used to run right after `container.wait` inside #setup, but newer async-container
			# calls #setup from #start/#restart and must not block there, so run it when the container stops.
			def stop(*)
				super
				@job&.teardown
				@job = nil
			end

			def run_instance(instance, id)
				@job.job_id = id
				instance.ready!
				Sync do
					@job.execute
				end
			rescue Exception => e
				@job.handle_exception(e)
			end
		end
	end
end
