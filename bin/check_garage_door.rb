#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative "../lib/garage_door_monitor"

begin
  ratgdo_ip = ENV.fetch("RATGDO_IP")
  ntfy_url = ENV.fetch("NTFY_URL", "https://ntfy.sh")
  ntfy_topic = ENV.fetch("NTFY_TOPIC")
  open_threshold_minutes = Integer(ENV.fetch("OPEN_THRESHOLD_MINUTES", 15))

  monitor = GarageDoorMonitor.new(ratgdo_ip:, ntfy_url:, ntfy_topic:, open_threshold_minutes:)
  result = monitor.check

  case result
  when :notified
    $stdout.puts "Notification sent"
  when :unreachable
    $stdout.puts "Unreachable notification sent"
  when :ok
    $stdout.puts "Door OK"
  end
rescue => e
  $stderr.puts "ERROR: #{e.message}"
  exit 1
end
