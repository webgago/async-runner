# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.2.0] - Unreleased

This release contains behavior changes that may affect existing scripts and callers; see "Changed" and "Fixed".

### Changed

- **Requires Ruby >= 3.3.** Dependencies updated and pinned: `async ~> 2.46`, `async-container ~> 0.38` (`samovar ~> 2.1`).
- **Exit code:** the process now exits with status 1 (and logs the number of failed instances) when an instance
  crashes with an unhandled exception and `--restart` is not given. Graceful stop (SIGINT/SIGTERM) and exceptions
  handled by `rescue_from` still exit 0.
- **Exit code:** `run` with a missing `-f`, `-f` without a value, or a file that does not exist or is not readable
  now prints the usage and exits with status 1 (it used to exit 0). `--help` and `--version` still exit 0.
- **SIGTERM** now stops the run gracefully like SIGINT (behavior inherited from `async-container` 0.38).
- Each container instance now works on its own copy of the job (own `job_id`, concurrency limit and barrier).
  State captured by the script (for example values prepared in `setup`) is still shared with the copies.
  `job_id` is now distinct per instance, including in `--hybrid` mode (`fork index * threads + thread index`).
- `setup` and `teardown` called without a block no longer invoke anything. Registering (DSL) and running them are
  now separate methods internally (`run_setup`/`run_teardown`).
- `teardown` runs when the container stops (not on `--restart`/SIGHUP restarts).
- Scripts are read as UTF-8 regardless of the locale.
- The development dependencies `rspec` and `bundler` were dropped; `rake` was added.

### Fixed

- Forked and hybrid instances no longer keep running unsupervised (re-parented to PID 1) when the controller dies
  without cleanup (`SIGKILL`, crash, ...). They detect the loss of the controller and shut down gracefully like on
  `SIGTERM`; an instance still alive after 10 seconds is killed.
- A broken `stdout`/`stderr` (for example `async-runner run ... | head -1`) no longer leaves instances running: the
  controller's stop is no longer aborted by the failing logger, and after an unexpected controller error instances
  are stopped gracefully (not killed outright) before the process exits with status 1 (`exe/async-runner` no longer
  uses `exit!`).
- Exceptions raised inside `async` and `each_task` blocks are now routed through `rescue_from` handlers.
- Unhandled exceptions are re-raised instead of being swallowed, so a crashing instance is visible as a failure.
- `each_task(..., progress: true)` now always advances the progress indicator, also when a task raised (via `ensure`).
- A missing, unreadable or non-file job script now raises a clear `ArgumentError` instead of an obscure error.
- Adapted to the current `console` and `async-container` APIs.

### Added

- `Rakefile` with `bundler/gem_tasks` (`rake build`, `rake install`, `rake release`) and `rake test` (runs sus).
- GitHub Actions workflow (Ruby 3.3, 3.4 and head on Ubuntu and macOS).
- A test suite (sus) with coverage reporting: job DSL, CLI options, controller lifecycle, failure/exit codes and
  end-to-end runs through the real executable (forked, threaded and hybrid).
- Gem metadata (source, changelog and bug tracker URIs, MFA requirement) and a full gem description.
- README: documented the full script DSL, exit codes, signals and hybrid mode.

## 0.1.1 - 0.1.3

Earlier patch releases were not documented in this changelog.

## [0.1.0] - 2022-10-25

- Initial release.
