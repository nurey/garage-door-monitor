# frozen_string_literal: true

require "bundler/setup"
require "minitest/autorun"
require "vcr"
require "webmock/minitest"
require_relative "../lib/garage_door_monitor"

VCR.configure do |config|
  config.cassette_library_dir = "test/cassettes"
  config.hook_into :webmock
  config.default_cassette_options = { record: :none }
end
