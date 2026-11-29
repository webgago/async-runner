# Async::Runner

Runs a Ruby script in parallel: in several forked processes, threads, or both, with a small DSL for setup,
per-instance work, bounded async tasks, error handling and teardown.

[![Test](https://github.com/webgago/async-runner/actions/workflows/test.yaml/badge.svg)](https://github.com/webgago/async-runner/actions/workflows/test.yaml)

## Features

This gem is based on [Async::Container](https://github.com/socketry/async-container) and inherits its features.

- Multi-process (`--forked`, the default), multi-thread (`--threaded`) and hybrid (`--hybrid`) containers.
- Number of instances defaults to the number of processors.
- Direct integration with systemd using `$NOTIFY_SOCKET`.
- Optional restart of failed instances (`--restart`).
- Bounded concurrency of async tasks per instance (`-j/--jobs`).

## Requirements

Ruby >= 3.3 (`async ~> 2.46`, `async-container ~> 0.38`).

## Installation

Add this line to your application's Gemfile:

```ruby
gem 'async-runner'
```

And then execute:

    $ bundle install

Or install it yourself as:

    $ gem install async-runner

## Usage

```
$ async-runner --help
async-runner [-h/--help] [-v/--version] <command>
	Scalable multi-thread multi-process container

	[-h/--help]     Print out help information.                
	[-v/--version]  Print out the application version.         
	<command>       Only ["run", Async::Runner::Commands::Run].

	run [--verbose | --quiet] [-h/--help] [-v/--version] [--restart] [--forked | --threaded | --hybrid] [-n/--count <count>] [--forks <count>] [--threads <count>] [-j/--jobs <count>] [-f/--file <file>]
		[--verbose | --quiet]               Verbosity of output for debugging.     
		[-h/--help]                         Print out help information.            
		[-v/--version]                      Print out the application version.     
		[--restart]                         Restart containers if they fail        
		[--forked | --threaded | --hybrid]  Select a specific parallelism model.     (default: forked)
		[-n/--count <count>]                Number of instances to start.            (default: 12)    
		[--forks <count>]                   Number of forks (hybrid only).         
		[--threads <count>]                 Number of threads (hybrid only).       
		[-j/--jobs <count>]                 Maximum number of async, parallel jobs.  (default: 1000)  
		[-f/--file <file>]                  File to run in containers              
```

The default for `--count` is the number of processors of the machine (12 in the output above).

**Security:** `-f/--file` evaluates the file as Ruby code in the runner process. Only run scripts you trust.

Let's suppose you have the following script, `script.rb`:

```ruby
setup do
  logger.info "Setup phase. Executed once..."
end

run do |job|
  logger.info "Run"

  10.times do |i|
    job.async do
      sleep 1
      logger.info job, "Done #{i}"
    end
  end
  logger.info "Done"
end
```

Run this script with the following command:

```bash
bundle exec async-runner run --count 1 --jobs 2 -f script.rb
```

This command makes sure there are only 2 async tasks at a time. In other words it runs 2 tasks, waits 1 second and
runs 2 more. You can limit the number of concurrent tasks with the `-j/--jobs` option. Note that "Done" is logged
before the last tasks finish: the `run` block only waits for a free slot to schedule the last tasks, and the instance
finishes once all of its tasks have finished. Output when run in a terminal (log lines are JSON when stdout is not a
terminal):

```
 0.00s     info: Setup phase. Executed once... [ec=0x218] [pid=12050] [2026-11-27 13:33:24 -0500]
 0.00s     info: Run [ec=0x228] [pid=12165] [2026-11-27 13:33:24 -0500]
 1.00s     info: Runner [oid=0x230] [ec=0x238] [pid=12165] [2026-11-27 13:33:25 -0500]
               | Done 0
 1.01s     info: Runner [oid=0x230] [ec=0x240] [pid=12165] [2026-11-27 13:33:25 -0500]
               | Done 1
 2.01s     info: Runner [oid=0x230] [ec=0x248] [pid=12165] [2026-11-27 13:33:26 -0500]
               | Done 2
 ...
 4.02s     info: Done [ec=0x228] [pid=12165] [2026-11-27 13:33:28 -0500]
 5.02s     info: Runner [oid=0x230] [ec=0x278] [pid=12165] [2026-11-27 13:33:29 -0500]
               | Done 8
 5.02s     info: Runner [oid=0x230] [ec=0x280] [pid=12165] [2026-11-27 13:33:29 -0500]
               | Done 9
 5.14s     info: Async::Container::Forked [oid=0x238] [ec=0x218] [pid=12050] [2026-11-27 13:33:29 -0500]
               | Stopping container...
```

(Container startup messages and the "Done 3" to "Done 7" lines are omitted from the listing above.)

### Script DSL

The script is evaluated inside a job object, so these methods are available at the top level of the script:

```ruby
setup do
  # Runs once in the parent process, before the instances start.
  # Anything it prepares (local variables, constants) is visible to the other blocks.
end

rescue_from SomeError do |exception|
  # Runs when `SomeError` (or a subclass, matched with is_a?) is raised.
end

run do |job|
  # Runs in every instance (a child process or thread).
  # `job` is the same object as `self`, so `job.async { }` and `async { }` are equivalent.

  async do
    # A concurrent task, limited by -j/--jobs.
  end

  each_task items, progress: true do |item|
    # One concurrent task per item; optionally shows a progress indicator.
  end
end

run do
  # Starts only after the first `run` block and all tasks started in it have finished.
end

teardown do
  # Runs once in the parent process, after the instances have stopped.
end
```

Available inside the blocks:

| Method | Meaning |
| --- | --- |
| `instances_count` | Value of `--count`. |
| `job_id` | Index of this instance, `0` to `instances_count - 1` (in `run` and `rescue_from` blocks). |
| `logger` | `Console.logger`. |
| `async { }` | Run the block as a concurrent task (bounded by `--jobs`). |
| `each_task(items, subject = ..., progress: false) { \|item\| }` | Run the block for each item as a concurrent task. |

How it works:

- `each_task` (like `async`) does **not** wait for its tasks to finish: it schedules them and moves on. The one
  exception is the `--jobs` limit: once that many tasks are running, scheduling the next one blocks until a slot is
  free. The tasks are awaited by a barrier after each `run` block returns, before the next `run` block starts, and once
  more at the end. So code placed after `each_task` in the same `run` block runs while the last tasks are still going.
- `rescue_from(klass)` handlers apply to exceptions raised in `run` blocks and in `async`/`each_task` tasks. A handler
  matches when `exception.is_a?(klass)`; **all** matching handlers run, in the order they were registered. If no
  handler matches, the exception is not swallowed: the instance fails (see exit codes below). A handled exception in a
  task does not stop other tasks. Interrupt/SIGTERM during a run also go through matching handlers.
- Every instance works on its own copy of the job, so `job_id` is distinct per instance and each instance has its own
  concurrency limit (`--jobs` applies per instance).
- `setup`/`teardown` blocks receive the job as an argument and run in the parent process (not in an instance), so
  `job_id` is not set there.

### Exit codes

| Code | When |
| --- | --- |
| 0 | Clean run, exceptions handled by `rescue_from`, graceful stop by SIGINT or SIGTERM. |
| 1 | An instance crashed with an unhandled exception and `--restart` was not given (the number of failed instances is logged), or `-f` is missing or not a readable file (the usage is printed). |

With `--restart`, crashed instances are restarted and are not reported as a failed run.
`--help`/`-h` and `--version` print their output and exit with 0.

### Signals

- `SIGINT`, `SIGTERM`: graceful stop. Instances are stopped, then `teardown` runs in the parent.
- `SIGHUP`: restarts the child instances. `teardown` is not run on a restart, but `setup` is run again.
- Controller killed abruptly (`SIGKILL`, a crash, ...): forked and hybrid instances notice that the controller is
  gone and stop themselves the same way as on `SIGTERM` (`rescue_from` handlers and `ensure` blocks run, in-flight
  tasks get time to finish); an instance that has not exited after 10 seconds is killed. Without this they would be
  re-parented to PID 1 and keep running unsupervised. `teardown` is not run, as that runs in the controller.
  Threaded instances live in the controller process and die with it.
- If the controller dies of an unexpected error (including a broken `stdout`/`stderr`, as with
  `async-runner run ... | head`) it stops its instances gracefully before exiting with status 1.

### Container models

- `--forked` (default): `--count` processes.
- `--threaded`: `--count` threads in one process.
- `--hybrid`: processes that each run several threads. `--count` is the total, `--forks` defaults to
  `min(processors, count)` and `--threads` to `count / forks` rounded **down** (integer division), so the number of
  instances actually started is `forks * threads`, which can be less than `--count`
  (for example `--count 10 --forks 4` starts 8 instances).
  `job_id` is `fork index * threads + thread index`, unique and `0`-based. With `--restart` a restarted thread takes
  the next free slot, so after a crash its `job_id` is not guaranteed to be the one it replaced.

### Standalone script example

```ruby
#!/usr/bin/env bundle exec async-runner run -f
# frozen_string_literal: true

run do
  # your code goes here...
end
```

```bash
> chmod +x ./script.rb
> ./script.rb
```

See also `examples/batches.rb`.

## Development

After checking out the repo, run `bin/setup` to install dependencies. You can also run `bin/console` for an
interactive prompt.

Run the tests with `bundle exec sus` (or `bundle exec rake test`; `rake` runs the tests by default).

`bundle exec rake install` installs the gem onto your local machine and `bundle exec rake build` builds it into `pkg/`.
To release a new version, update the version in `lib/async/runner/version.rb` and `CHANGELOG.md`, then run
`bundle exec rake release`, which creates a git tag for the version, pushes commits and the tag, and pushes the
`.gem` file to [rubygems.org](https://rubygems.org).

## Contributing

Bug reports and pull requests are welcome on GitHub at https://github.com/webgago/async-runner. This project is
intended to be a safe, welcoming space for collaboration, and contributors are expected to adhere to the
[code of conduct](https://github.com/webgago/async-runner/blob/main/CODE_OF_CONDUCT.md).

## License

The gem is available as open source under the terms of the [MIT License](https://opensource.org/licenses/MIT).

## Code of Conduct

Everyone interacting in the Async::Runner project's codebases, issue trackers, chat rooms and mailing lists is
expected to follow the [code of conduct](https://github.com/webgago/async-runner/blob/main/CODE_OF_CONDUCT.md).
