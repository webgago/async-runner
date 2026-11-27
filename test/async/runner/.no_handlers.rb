# Fixture: no rescue_from handlers; just waits (to be interrupted).
run do |job|
  $stdout.write "."
  $stdout.flush
  sleep
end
