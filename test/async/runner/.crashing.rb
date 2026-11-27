# Fixture: every start of an instance is recorded, then the instance crashes (unhandled).
run do |job|
  File.open(ENV.fetch("CRASH_FILE"), "a") {|f| f.puts "start"}
  raise "Crash on purpose"
end
