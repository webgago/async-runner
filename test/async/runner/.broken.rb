# Fixture: a job script whose setup phase fails.
setup do
  raise "Boom!"
end

run do |job|
end
