# frozen_string_literal: true

require_relative "lib/async/runner/version"

Gem::Specification.new do |spec|
  spec.name = "async-runner"
  spec.version = Async::Runner::VERSION

  spec.summary = "Run a Ruby script in parallel across processes and/or threads, with an async job DSL."
  spec.description = <<~DESCRIPTION
    async-runner is a command line tool built on async-container. It runs a Ruby script (with a small
    DSL: setup, run, teardown, rescue_from, async, each_task) in several forked processes, threads, or
    both, bounds the number of concurrent async tasks, and can restart failed instances.
  DESCRIPTION
  spec.authors = ["Anton Sozontov"]
  spec.license = "MIT"

  spec.homepage = "https://github.com/webgago/async-runner"
  spec.metadata = {
    "source_code_uri" => "https://github.com/webgago/async-runner",
    "changelog_uri" => "https://github.com/webgago/async-runner/blob/main/CHANGELOG.md",
    "bug_tracker_uri" => "https://github.com/webgago/async-runner/issues",
    "rubygems_mfa_required" => "true"
  }

  spec.files = Dir.glob("{lib,exe}/**/*", base: __dir__).select {|path| File.file?(File.join(__dir__, path))} +
    %w[README.md LICENSE.txt CHANGELOG.md]
  spec.bindir = "exe"
  spec.executables = ["async-runner"]
  spec.required_ruby_version = ">= 3.3"

  spec.add_dependency "async", "~> 2.46"
  spec.add_dependency "async-container", "~> 0.38"
  spec.add_dependency "samovar", "~> 2.1"

  spec.add_development_dependency "covered", "~> 0.30"
  spec.add_development_dependency "rake", "~> 13.0"

  spec.add_development_dependency "bake-test", "~> 0.3"
  spec.add_development_dependency "bake-test-external", "~> 0.6"
  spec.add_development_dependency "sus", "~> 0.38"
end
