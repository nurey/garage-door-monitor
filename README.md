# Garage Door Monitor

Monitors a [ratgdo](https://github.com/PaulWieland/ratgdo) garage door opener and sends push notifications via [ntfy](https://ntfy.sh) when the door has been open too long. Reminders every 5 minutes until closed.

Tested with [homekit-ratgdo](https://github.com/ratgdo/homekit-ratgdo) firmware v2.1.4 on a ratgdo v2.53i board (Security+ 2.0, purchased October 2024). Requires Ruby 3.3+.

## Setup

1. Install the ntfy app on your iPhone and subscribe to a secret topic (use a UUID)
2. Set your topic in `config/garage_door_monitor.env`
3. Optionally set `OPEN_THRESHOLD_MINUTES` to change the notification threshold (default: 15)
4. Optionally set `NTFY_URL` to use a self-hosted ntfy server (default: `https://ntfy.sh`)
5. Deploy: `./deploy.sh`

## How It Works

A Ruby script runs every 5 minutes via systemd timer. Each run:

1. Fetches `http://<ratgdo-ip>/status.json` (retrying a few times on a network error)
2. If the door is open and has been for longer than the threshold (default 15 minutes), sends a push notification
3. If the ratgdo can't be reached after retries, logs a warning to the journal and sends a default-priority notification — repeating every run until it's reachable again
4. Otherwise exits silently

No state files, no gems, no database.

## Configuration

All configuration is via environment variables in `config/garage_door_monitor.env`:

| Variable | Required | Default | Description |
|----------|----------|---------|-------------|
| `RATGDO_IP` | Yes | — | IP address of your ratgdo device |
| `NTFY_TOPIC` | Yes | — | ntfy topic to publish notifications to |
| `OPEN_THRESHOLD_MINUTES` | No | `15` | Minutes before first alert |
| `NTFY_URL` | No | `https://ntfy.sh` | ntfy server URL |

## Project Structure

```
├── bin/check_garage_door.rb         # CLI entrypoint
├── lib/garage_door_monitor.rb       # Core logic (stdlib only: net/http, json, uri)
├── config/garage_door_monitor.env   # Environment config (gitignored)
├── systemd/                         # systemd oneshot service + 5-minute timer
├── deploy.sh                        # rsync + systemd setup via SSH
└── test/                            # minitest + VCR + webmock
```

## Deployment

`deploy.sh` rsyncs the project to a remote host and sets up systemd user units. Override the defaults with env vars:

```
DEPLOY_USER=pi DEPLOY_HOST=192.168.1.50 DEPLOY_DIR=garage-monitor ./deploy.sh
```

## Self-Hosting ntfy

The default config uses the free public server at `ntfy.sh`. To self-host:

1. Install ntfy on your server ([docs](https://docs.ntfy.sh/install/))
2. Set up HTTPS via a reverse proxy (nginx, caddy, etc.)
3. Set `NTFY_URL` in your env file (e.g. `NTFY_URL=https://ntfy.example.com`)
4. Point the ntfy iPhone app at your server in Settings > Default server

Self-hosting gives you full control over message retention, access control, and removes any dependency on the public server.

## Testing

```
bundle install
bundle exec rake test
```

## Manual Run

```
env $(cat config/garage_door_monitor.env | xargs) ruby bin/check_garage_door.rb
```

## Contributing

Ruby stdlib only at runtime — no gems. Test dependencies (minitest, VCR, webmock) are in the Gemfile under the `:test` group.

VCR cassettes in `test/cassettes/` are recorded from the live ratgdo device and ntfy. Sensitive fields (MAC address, SSID, HomeKit QR payload) are automatically sanitized by the `before_record` hook in `test/test_helper.rb`. To re-record cassettes, use Docker to avoid macOS local network restrictions on Ruby:

```
docker compose run --rm test ruby -e '
  require "bundler/setup"; require "vcr"; require "webmock"
  WebMock.allow_net_connect!
  require_relative "test/test_helper"
  require_relative "lib/garage_door_monitor"
  VCR.configure { |c| c.default_cassette_options = { record: :all } }
  VCR.use_cassette("door_closed") do
    GarageDoorMonitor.new(ratgdo_ip: "10.0.0.166", ntfy_topic: "test-garage-topic").check
  end
'
```

Repeat for each cassette with the door in the appropriate state (`door_opening`, `door_open_under_15min`, `door_open_over_15min`).

## License

[MIT](LICENSE)
