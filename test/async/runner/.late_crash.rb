# Fixture: the instance becomes ready, runs for a short while and only then crashes (unhandled), so the
# crash happens after the container has finished starting up.
run do |job|
  sleep 0.5
  raise "Late crash on purpose"
end
