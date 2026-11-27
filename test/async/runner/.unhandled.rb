# Fixture: no rescue_from handlers at all; the run block crashes.
run do |job|
  raise "Unhandled crash"
end
