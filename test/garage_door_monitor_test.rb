# frozen_string_literal: true

require "test_helper"

class GarageDoorMonitorTest < Minitest::Test
  def setup
    @monitor = GarageDoorMonitor.new(
      ratgdo_ip: "10.0.0.166",
      ntfy_topic: "test-garage-topic"
    )
  end

  def test_door_closed_no_notification
    VCR.use_cassette("door_closed") do
      result = @monitor.check
      assert_equal :ok, result
    end
  end

  def test_door_open_over_15min_sends_notification
    VCR.use_cassette("door_open_over_15min") do
      result = @monitor.check
      assert_equal :notified, result
    end
  end

  def test_door_open_under_15min_no_notification
    VCR.use_cassette("door_open_under_15min") do
      result = @monitor.check
      assert_equal :ok, result
    end
  end

  def test_door_opening_no_notification
    VCR.use_cassette("door_opening") do
      result = @monitor.check
      assert_equal :ok, result
    end
  end
end
