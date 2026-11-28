# Fixture: an instance that is idle and never writes anything (like a consumer waiting for messages).
# Records its process id in the directory named by PIDS_DIR, and "graceful" when it is stopped via the
# same signal path as SIGTERM (so that rescue_from handlers still run).
dir = ENV.fetch("PIDS_DIR")
note = ->(name) {File.open(File.join(dir, name), "a") {|f| f.puts Process.pid}}

rescue_from(Async::Container::Interrupt) {note.("graceful.#{Process.pid}")}
rescue_from(Async::Container::Terminate) {note.("graceful.#{Process.pid}")}

run do
  note.("pid.#{Process.pid}")
  sleep
end
