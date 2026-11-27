# frozen_string_literal: true

require "async"
require "timeout"
require "tempfile"
require "async/runner/job"

# Defined on Object so that job scripts (evaluated inside Job) can see them.
Object.const_set(:JobTestError, Class.new(StandardError)) unless defined?(::JobTestError)
Object.const_set(:JobTestSubError, Class.new(::JobTestError)) unless defined?(::JobTestSubError)

describe Async::Runner::Job do
	def script(source)
		file = Tempfile.new(["job", ".rb"])
		file.write(source)
		file.close
		(@files ||= []) << file
		file.path
	end

	def after(error = nil)
		@files&.each(&:unlink)
		super
	end

	def build(source, **options)
		Async::Runner::Job.new(script(source), **options)
	end

	with "a missing script file" do
		it "raises an ArgumentError naming the path" do
			expect do
				Async::Runner::Job.new("/nonexistent/dir/job.rb", count: 1)
			end.to raise_exception(ArgumentError, message: be =~ %r{/nonexistent/dir/job\.rb})
		end

		it "raises an ArgumentError for a directory" do
			expect do
				Async::Runner::Job.new(Dir.tmpdir, count: 1)
			end.to raise_exception(ArgumentError, message: be =~ /not a file/)
		end
	end

	with "a script with non-ASCII characters" do
		it "loads as UTF-8 regardless of the default external encoding" do
			path = script("$job_test_text = 'caf\u00e9 \u{1F680}'\n")
			previous = Encoding.default_external
			begin
				Warning[:deprecated] = false
				Encoding.default_external = Encoding::US_ASCII
				Async::Runner::Job.new(path, count: 1)
			ensure
				Encoding.default_external = previous
			end
			expect($job_test_text).to be == "caf\u00e9 \u{1F680}"
		end
	end

	with "option defaults" do
		it "does not require :jobs" do
			$job_test_ran = 0
			job = build("run { async { $job_test_ran += 1 } }", count: 1)
			Sync {job.execute}
			expect($job_test_ran).to be == 1
		end

		it "defaults :jobs to MAX_FIBERS" do
			job = build("", count: 1)
			expect(job.options[:jobs]).to be == Async::Runner::Job::DEFAULT_JOBS
			expect(Async::Runner::Job::DEFAULT_JOBS).to be == 1000
		end

		it "keeps an explicit :jobs" do
			job = build("", count: 1, jobs: 3)
			expect(job.options[:jobs]).to be == 3
		end
	end

	with "#handle_exception" do
		it "matches subclasses (is_a?)" do
			job = build(<<~RUBY, count: 1)
				$job_test_seen = []
				rescue_from(JobTestError) {|e| $job_test_seen << :parent}
			RUBY
			job.handle_exception(::JobTestSubError.new)
			expect($job_test_seen).to be == [:parent]
		end

		it "runs every matching handler" do
			job = build(<<~RUBY, count: 1)
				$job_test_seen = []
				rescue_from(JobTestError) {|e| $job_test_seen << :first}
				rescue_from(StandardError) {|e| $job_test_seen << :second}
				rescue_from(ArgumentError) {|e| $job_test_seen << :never}
			RUBY
			job.handle_exception(::JobTestError.new)
			expect($job_test_seen).to be == [:first, :second]
		end

		it "re-raises when no handler matches" do
			job = build("rescue_from(ArgumentError) {}", count: 1)
			expect {job.handle_exception(::JobTestError.new("boom"))}.to raise_exception(::JobTestError, message: be =~ /boom/)
		end

		it "re-raises when there are no handlers" do
			job = build("", count: 1)
			expect {job.handle_exception(::JobTestError.new)}.to raise_exception(::JobTestError)
		end
	end

	with "exceptions in run blocks" do
		it "routes them through rescue_from" do
			job = build(<<~RUBY, count: 1)
				$job_test_seen = []
				rescue_from(JobTestError) {|e| $job_test_seen << e.class}
				run { raise JobTestSubError }
				run { $job_test_seen << :second_block }
			RUBY
			Sync {job.execute}
			expect($job_test_seen).to be == [JobTestSubError, :second_block]
		end

		it "propagates unhandled errors" do
			job = build("run { raise JobTestError, 'unhandled' }", count: 1)
			expect {Sync {job.execute}}.to raise_exception(::JobTestError)
		end
	end

	with "exceptions in async tasks" do
		it "routes them through rescue_from and lets other tasks finish" do
			job = build(<<~RUBY, count: 1, jobs: 2)
				$job_test_seen = []
				$job_test_done = []
				rescue_from(JobTestError) {|e| $job_test_seen << e.message}
				run do
					5.times do |i|
						async do
							sleep 0.01
							raise JobTestError, "task \#{i}" if i.odd?
							$job_test_done << i
						end
					end
				end
				run { $job_test_seen << :after_barrier }
			RUBY
			Sync {job.execute}
			expect($job_test_done.sort).to be == [0, 2, 4]
			expect($job_test_seen.first(2).sort).to be == ["task 1", "task 3"]
			expect($job_test_seen.last).to be == :after_barrier
		end

		it "gives handlers access to the instance job" do
			job = build(<<~RUBY, count: 1)
				$job_test_seen = []
				rescue_from(JobTestError) {|e| $job_test_seen << job_id}
				run { async { raise JobTestError } }
			RUBY
			job = job.for_instance(7)
			Sync {job.execute}
			expect($job_test_seen).to be == [7]
		end

		it "does not hang and propagates when unhandled" do
			job = build(<<~RUBY, count: 1, jobs: 1)
				run do
					3.times {|i| async { raise JobTestError, 'bad' if i == 0; sleep 0.01 }}
				end
			RUBY
			expect do
				Timeout.timeout(5) {Sync {job.execute}}
			end.to raise_exception(::JobTestError)
		end
	end

	with "#each_task" do
		class FakeProgress
			attr_reader :increments, :total
			def initialize(total); @total = total; @increments = 0; end
			def increment; @increments += 1; end
		end

		class FakeLogger
			attr_reader :bars
			def initialize; @bars = []; end
			def progress(subject, total, **)
				FakeProgress.new(total).tap {|bar| @bars << bar}
			end
		end

		it "increments progress even when the block fails, and completes the bar" do
			job = build(<<~RUBY, count: 1, jobs: 2)
				rescue_from(JobTestError) {}
				run do
					each_task [1, 2, 3, 4], progress: true do |i|
						raise JobTestError if i.even?
					end
				end
			RUBY
			logger = FakeLogger.new
			job.define_singleton_method(:logger) {logger}
			Sync {job.execute}
			expect(logger.bars.size).to be == 1
			expect(logger.bars.first.increments).to be == 4
		end

		it "works with the real console progress API" do
			job = build("run { each_task [1, 2, 3], progress: true do |i| end }", count: 1)
			Sync {job.execute}
		end

		it "does not create a progress bar by default" do
			job = build("run { each_task([1]) {} }", count: 1)
			logger = FakeLogger.new
			job.define_singleton_method(:logger) {logger}
			Sync {job.execute}
			expect(logger.bars.size).to be == 0
		end
	end

	with "#for_instance" do
		it "gives each instance its own job_id, barrier and shared blocks" do
			parent = build(<<~RUBY, count: 2)
				shared = []
				setup { shared << :setup }
				run { $job_test_ids << [job_id, shared.dup] }
			RUBY
			$job_test_ids = []
			parent.setup
			a = parent.for_instance(0)
			b = parent.for_instance(1)
			expect(a.job_id).to be == 0
			expect(b.job_id).to be == 1
			expect(parent.job_id).to be_nil
			Sync {a.execute; b.execute}
			expect($job_test_ids).to be == [[0, [:setup]], [1, [:setup]]]
		end
	end
end
