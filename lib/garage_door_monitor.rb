# frozen_string_literal: true

require "net/http"
require "json"
require "uri"

class GarageDoorMonitor
  OPEN_THRESHOLD_MS = 900_000

  def initialize(ratgdo_ip:, ntfy_topic:)
    @ratgdo_ip = ratgdo_ip
    @ntfy_topic = ntfy_topic
  end

  def check
    status = fetch_status
    return :ok unless status["garageDoorState"] == "Open"
    return :ok if status["doorUpdateAt"] < OPEN_THRESHOLD_MS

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
      response = Net::HTTP.get_response(uri)
      JSON.parse(response.body)
    rescue JSON::ParserError
      raise if attempts >= 3
      sleep 2
      retry
    end
  end

  def send_notification(minutes)
    uri = URI("https://ntfy.sh/#{@ntfy_topic}")
    request = Net::HTTP::Post.new(uri)
    request["Title"] = "Garage Door Alert"
    request["Priority"] = "high"
    request["Tags"] = "rotating_light"
    request.body = "Garage door has been open for #{minutes} minutes"

    Net::HTTP.start(uri.hostname, uri.port, use_ssl: true) do |http|
      http.request(request)
    end
  end
end
