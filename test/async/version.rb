# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2022, by Anton Sozontov.

require 'async/runner'

describe Async::Runner::VERSION do
  it "has a major.minor.patch version" do
    expect(subject).to be =~ /\d+\.\d+\.\d+/
  end
end
