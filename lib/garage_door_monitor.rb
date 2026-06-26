# frozen_string_literal: true

require "net/http"
require "json"
require "uri"

class GarageDoorMonitor
  DEFAULT_OPEN_THRESHOLD_MINUTES = 15
  DEFAULT_NTFY_URL = "https://ntfy.sh"
  NETWORK_ERRORS = [
    Errno::ECONNREFUSED,
    Errno::EHOSTUNREACH,
    Errno::ENETUNREACH,
    Errno::ETIMEDOUT,
    Net::OpenTimeout,
    Net::ReadTimeout,
    SocketError
  ].freeze

  def initialize(ratgdo_ip:, ntfy_url: DEFAULT_NTFY_URL, ntfy_topic:, open_threshold_minutes: DEFAULT_OPEN_THRESHOLD_MINUTES, retry_delay: 2)
    @ratgdo_ip = ratgdo_ip
    @ntfy_url = ntfy_url.chomp("/")
    @ntfy_topic = ntfy_topic
    @open_threshold_ms = open_threshold_minutes * 60_000
    @retry_delay = retry_delay
  end

  def check
    status =
      begin
        fetch_status
      rescue *NETWORK_ERRORS => e
        $stderr.puts "WARNING: ratgdo unreachable at #{@ratgdo_ip}: #{e.message}"
        send_unreachable_notification
        return :unreachable
      end

    return :ok unless status["garageDoorState"] == "Open"
    return :ok if status["doorUpdateAt"] < @open_threshold_ms

    minutes = status["doorUpdateAt"] / 60_000
    send_notification(minutes)
    :notified
  end

  private

  def fetch_status
    uri = URI("http://#{@ratgdo_ip}/status.json")
    attempts = 0
    begin
      attempts += 1
      response = Net::HTTP.start(uri.hostname, uri.port, open_timeout: 5, read_timeout: 5) do |http|
        http.request(Net::HTTP::Get.new(uri))
      end
      JSON.parse(response.body)
    rescue JSON::ParserError, *NETWORK_ERRORS
      raise if attempts >= 3
      sleep @retry_delay
      retry
    end
  end

  def send_unreachable_notification
    post_ntfy(
      title: "Garage Door Monitor",
      priority: "default",
      tags: "warning",
      body: "Cannot reach ratgdo at #{@ratgdo_ip}"
    )
  end

  def send_notification(minutes)
    post_ntfy(
      title: "Garage Door Alert",
      priority: "high",
      tags: "rotating_light",
      body: "Garage door has been open for #{minutes} minutes"
    )
  end

  def post_ntfy(title:, priority:, tags:, body:)
    uri = URI("#{@ntfy_url}/#{@ntfy_topic}")
    request = Net::HTTP::Post.new(uri)
    request["Title"] = title
    request["Priority"] = priority
    request["Tags"] = tags
    request.body = body

    response = Net::HTTP.start(uri.hostname, uri.port, use_ssl: uri.scheme == "https") do |http|
      http.request(request)
    end

    $stderr.puts "WARNING: ntfy responded #{response.code}: #{response.body}" unless response.is_a?(Net::HTTPSuccess)
  end
end
