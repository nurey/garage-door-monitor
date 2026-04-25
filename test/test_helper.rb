# frozen_string_literal: true

require "bundler/setup"
require "minitest/autorun"
require "vcr"
require "webmock/minitest"
require_relative "../lib/garage_door_monitor"

SANITIZE_FIELDS = {
  "deviceName" => "Garage Door",
  "macAddress" => "00:00:00:00:00:00",
  "wifiSSID" => "MyNetwork",
  "wifiBSSID" => "00:00:00:00:00:00",
  "accessoryID" => "00:00:00:00:00:00",
  "qrPayload" => "X-HM://0000000000000"
}.freeze

VCR.configure do |config|
  config.cassette_library_dir = "test/cassettes"
  config.hook_into :webmock
  config.default_cassette_options = { record: :none }

  config.before_record do |interaction|
    body = interaction.response.body
    if interaction.response.headers&.dig("Content-Type")&.include?("application/json")
      parsed = JSON.parse(body) rescue nil
      if parsed.is_a?(Hash)
        SANITIZE_FIELDS.each do |key, replacement|
          parsed[key] = replacement if parsed.key?(key)
        end
        interaction.response.body = JSON.generate(parsed)
      end
    end
  end
end
