# Fixture: reduced, deterministic copy of examples/batches.rb used by the end-to-end tests.
# Every instance processes two items, then fails deterministically (handled by rescue_from),
# and finally runs a short clean-up block.
class BatchError < StandardError
end

queues = Hash.new {|hash, key| hash[key] = []}

setup do
  $stdout.puts "setup instances=#{instances_count}"
  $stdout.flush
  iterator = instances_count.times.cycle
  (instances_count * 2).times {|i| queues[iterator.next] << i}
end

rescue_from BatchError do |error|
  $stdout.puts "instance #{job_id} handled #{error.message} 💣"
  $stdout.flush
end

run do
  each_task queues[job_id], progress: true do |item|
    sleep 0.05
    $stdout.puts "instance #{job_id} item #{item}"
    $stdout.flush
  end
  raise BatchError, "deterministic failure"
end

run do
  $stdout.puts "instance #{job_id} cleanup 🧹"
  $stdout.flush
  sleep 0.1
end

teardown do
  $stdout.puts "teardown 🥳"
  $stdout.flush
end
