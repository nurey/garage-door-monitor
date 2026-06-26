# frozen_string_literal: true

require "test_helper"

class GarageDoorMonitorTest < Minitest::Test
  def setup
    @monitor = GarageDoorMonitor.new(
      ratgdo_ip: "10.0.0.166",
      ntfy_topic: "test-garage-topic",
      retry_delay: 0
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

  def test_ratgdo_unreachable_sends_notification
    WebMock.stub_request(:get, "http://10.0.0.166/status.json")
           .to_raise(Errno::ECONNREFUSED)
    ntfy = WebMock.stub_request(:post, "https://ntfy.sh/test-garage-topic")
                  .to_return(status: 200, body: "{}")

    result = @monitor.check

    assert_equal :unreachable, result
    assert_requested(ntfy)
    assert_requested(:get, "http://10.0.0.166/status.json", times: 3)
  end

  def test_transient_network_error_recovers_without_alert
    closed = '{"garageDoorState":"Closed","doorUpdateAt":0,"doorOpenAt":0,"doorCloseAt":0,"upTime":1}'
    WebMock.stub_request(:get, "http://10.0.0.166/status.json")
           .to_raise(Errno::ECONNREFUSED).then
           .to_return(status: 200, body: closed, headers: { "Content-Type" => "application/json" })
    ntfy = WebMock.stub_request(:post, "https://ntfy.sh/test-garage-topic")

    result = @monitor.check

    assert_equal :ok, result
    assert_not_requested(ntfy)
  end

  def test_ntfy_unreachable_raises_error
    WebMock.stub_request(:get, "http://10.0.0.166/status.json")
           .to_return(
             status: 200,
             body: '{"garageDoorState":"Open","doorUpdateAt":1380000,"doorOpenAt":1380000,"doorCloseAt":9999999,"upTime":841679381}',
             headers: { "Content-Type" => "application/json" }
           )
    WebMock.stub_request(:post, "https://ntfy.sh/test-garage-topic")
           .to_raise(Errno::ECONNREFUSED)

    assert_raises(Errno::ECONNREFUSED) do
      @monitor.check
    end
  end

  def test_retries_on_truncated_json
    truncated = '{"garageDoorState":"Open","doorUpd'
    valid = '{"garageDoorState":"Open","doorUpdateAt":1380000,"doorOpenAt":1380000,"doorCloseAt":9999999,"upTime":841679381}'

    WebMock.stub_request(:get, "http://10.0.0.166/status.json")
           .to_return(
             { status: 200, body: truncated },
             { status: 200, body: valid }
           )
    WebMock.stub_request(:post, "https://ntfy.sh/test-garage-topic")
           .to_return(status: 200, body: '{}')

    result = @monitor.check
    assert_equal :notified, result

    assert_requested(:get, "http://10.0.0.166/status.json", times: 2)
  end

  def test_raises_after_3_failed_json_parses
    truncated = '{"garageDoorState":"Open","doorUpd'

    WebMock.stub_request(:get, "http://10.0.0.166/status.json")
           .to_return(status: 200, body: truncated)

    assert_raises(JSON::ParserError) do
      @monitor.check
    end

    assert_requested(:get, "http://10.0.0.166/status.json", times: 3)
  end

  def test_custom_threshold_notifies_when_exceeded
    monitor = GarageDoorMonitor.new(
      ratgdo_ip: "10.0.0.166",
      ntfy_topic: "test-garage-topic",
      open_threshold_minutes: 5,
      retry_delay: 0
    )

    WebMock.stub_request(:get, "http://10.0.0.166/status.json")
           .to_return(
             status: 200,
             body: '{"garageDoorState":"Open","doorUpdateAt":600000,"doorOpenAt":600000,"doorCloseAt":9999999,"upTime":841679381}',
             headers: { "Content-Type" => "application/json" }
           )
    WebMock.stub_request(:post, "https://ntfy.sh/test-garage-topic")
           .to_return(status: 200, body: '{}')

    result = monitor.check
    assert_equal :notified, result
  end

  def test_notification_message_includes_duration
    WebMock.stub_request(:get, "http://10.0.0.166/status.json")
           .to_return(
             status: 200,
             body: '{"garageDoorState":"Open","doorUpdateAt":2700000,"doorOpenAt":2700000,"doorCloseAt":9999999,"upTime":841679381}',
             headers: { "Content-Type" => "application/json" }
           )
    WebMock.stub_request(:post, "https://ntfy.sh/test-garage-topic")
           .to_return(status: 200, body: '{}')

    @monitor.check

    assert_requested(:post, "https://ntfy.sh/test-garage-topic",
                     body: "Garage door has been open for 45 minutes")
  end
end
