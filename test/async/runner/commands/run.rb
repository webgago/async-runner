# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2022, by Anton Sozontov.

require 'async/runner/commands/run'
require 'async/runner/controller'
require 'async/runner/job'
require 'tmpdir'
require 'tempfile'

describe Async::Runner::Commands::Run do
  let(:command) { subject.parse(input) }

  with "defaults" do
    let(:input) { [] }

    it "is not verbose" do
      expect(command.verbose?).to be == false
    end

    it "is not quiet" do
      expect(command.quiet?).to be == false
    end

    it "is forked" do
      expect(command.container_class).to be == Async::Container::Forked
    end

    it "spawns Async::Container.processor_count forks" do
      expect(command.container_options[:count]).to be == Async::Container.processor_count
    end

    it "is runs Async::Runner::Job" do
      expect(command.job_class).to be == Async::Runner::Job
    end
  end

  with "hybrid" do
    let(:input) { ["--hybrid"] }

    it "is hybrid container" do
      expect(command.container_class).to be == Async::Container::Hybrid
    end

    it "spawns Async::Container.processor_count forks" do
      expect(command.container_options[:count]).to be == Async::Container.processor_count
    end
  end

  with "threaded" do
    let(:input) { ["--threaded"] }

    it "is threaded container" do
      expect(command.container_class).to be == Async::Container::Threaded
    end
  end

  with "given script file" do
    let(:input) { %W[--threaded --file #{File.expand_path('.broken.rb', __dir__ + '/..')}] }

    it 'runs a script' do
      expect { command.call }.to raise_exception(Async::Container::SetupError)
    end
  end

  with "version" do
    let(:input) { ["--version"] }

    it 'parses the --version flag' do
      expect(command.options[:version]).to be == true
    end

    it 'parses the -v short flag' do
      expect(subject.parse(["-v"]).options[:version]).to be == true
    end
  end

  with "help" do
    it 'parses -h and --help' do
      expect(subject.parse(["-h"]).options[:help]).to be == true
      expect(subject.parse(["--help"]).options[:help]).to be == true
    end
  end

  with "-n / --count" do
    it 'parses an integer count' do
      expect(subject.parse(["-n", "3"]).options[:count]).to be == 3
      expect(subject.parse(["--count", "5"]).options[:count]).to be == 5
    end

    it 'passes the count to the container options' do
      expect(subject.parse(["-n", "3"]).container_options[:count]).to be == 3
    end
  end

  with "-j / --jobs" do
    it 'defaults to MAX_FIBERS' do
      expect(subject.parse([]).options[:jobs]).to be == Async::Runner::Commands::Run::MAX_FIBERS
    end

    it 'parses an integer' do
      expect(subject.parse(["-j", "7"]).options[:jobs]).to be == 7
      expect(subject.parse(["--jobs", "9"]).options[:jobs]).to be == 9
    end
  end

  with "--forks and --threads" do
    it 'are part of the hybrid container options' do
      command = subject.parse(%w[--hybrid -n 8 --forks 2 --threads 4])
      expect(command.container_options).to be == {count: 8, forks: 2, threads: 4}
    end

    it 'are omitted from non-hybrid container options' do
      command = subject.parse(%w[--threaded -n 8 --forks 2 --threads 4])
      expect(command.container_options).to be == {count: 8}
    end

    it 'are unset by default' do
      command = subject.parse(["--hybrid"])
      expect(command.container_options.key?(:forks)).to be == false
      expect(command.container_options.key?(:threads)).to be == false
    end
  end

  with "--restart" do
    it 'is off by default' do
      expect(subject.parse([]).container_options.key?(:restart)).to be == false
    end

    it 'is passed to the container options' do
      expect(subject.parse(["--restart"]).container_options[:restart]).to be == true
      expect(subject.parse(%w[--hybrid --restart]).container_options[:restart]).to be == true
    end
  end

  with "--verbose and --quiet" do
    it 'parses --verbose' do
      command = subject.parse(["--verbose"])
      expect(command.verbose?).to be == true
      expect(command.quiet?).to be == false
    end

    it 'parses --quiet' do
      command = subject.parse(["--quiet"])
      expect(command.quiet?).to be == true
      expect(command.verbose?).to be == false
    end

    it 'lets the last one win' do
      command = subject.parse(%w[--verbose --quiet])
      expect(command.quiet?).to be == true
      expect(command.verbose?).to be == false
    end
  end

  with "-f / --file" do
    def capture_stdout
      original = $stdout
      $stdout = StringIO.new
      yield
      $stdout.string
    ensure
      $stdout = original
    end

    it 'has no file by default' do
      expect(subject.parse([]).file?).to be == false
    end

    it 'treats a missing value as no file' do
      command = subject.parse(["-f"])
      expect(command.file).to be_nil
      expect(command.file?).to be == false
    end

    it 'does not accept an option name as the file' do
      expect(subject.parse(["-f", "-f"]).file?).to be == false
      expect(subject.parse(["-f", "--file"]).file?).to be == false
    end

    it 'accepts a readable file' do
      path = File.expand_path('.broken.rb', __dir__ + '/..')
      expect(subject.parse(["-f", path]).file?).to be == true
      expect(subject.parse(["--file", path]).file?).to be == true
    end

    # Prints usage and exits with status 1, without starting a controller.
    def expect_usage_and_failure(command)
      output = capture_stdout do
        expect {command.call}.to raise_exception(SystemExit) {|error| expect(error.status).to be == 1}
      end
      expect(output).to be =~ %r(\[-f/--file <file>\])
    end

    it 'prints usage and fails when no file is given' do
      expect_usage_and_failure(subject.parse(["-f"]))
      expect_usage_and_failure(subject.parse([]))
    end

    it 'prints usage and succeeds for --help and -h' do
      ["-h", "--help"].each do |flag|
        expect(capture_stdout {subject.parse([flag]).call}).to be =~ %r(\[-f/--file <file>\])
      end
    end

    it 'prints usage and fails for a file that does not exist' do
      command = subject.parse(["-f", File.join(Dir.tmpdir, "async-runner-missing-#{Process.pid}.rb")])
      expect(command.file?).to be == false
      expect_usage_and_failure(command)
    end

    it 'prints usage and fails for an unreadable file' do
      file = Tempfile.new(["unreadable", ".rb"])
      file.close
      File.chmod(0o000, file.path)
      # Running as root: permissions are not enforced, so there is nothing to test.
      unless File.readable?(file.path)
        command = subject.parse(["-f", file.path])
        expect(command.file?).to be == false
        expect_usage_and_failure(command)
      end
    ensure
      file&.unlink
    end
  end
end
