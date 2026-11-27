# Fixture: every instance records the job_id it sees, after a delay (so racing instances overlap).
run do |job|
  sleep 0.3
  File.open(ENV.fetch("JOB_IDS_FILE"), "a") {|f| f.puts job_id.inspect}
  sleep
end
