# Fixture: records setup / run / teardown to the file named by LIFECYCLE_FILE.
log = ->(message) {File.open(ENV.fetch("LIFECYCLE_FILE"), "a") {|f| f.puts message}}

setup {log.("setup")}
teardown {log.("teardown")}

rescue_from(Async::Container::Interrupt) {}
rescue_from(Async::Container::Terminate) {}

run do |job|
  log.("run")
  sleep
end
