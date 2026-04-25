# Garage Door Monitor

Monitors a ratgdo garage door opener and sends push notifications via [ntfy](https://ntfy.sh) when the door has been open too long. Reminders every 5 minutes until closed.

## Setup

1. Install the ntfy app on your iPhone and subscribe to a secret topic (use a UUID)
2. Set your topic in `config/garage_door_monitor.env`
3. Optionally set `OPEN_THRESHOLD_MINUTES` to change the notification threshold (default: 15)
4. Optionally set `NTFY_URL` to use a self-hosted ntfy server (default: `https://ntfy.sh`)
5. Deploy: `./deploy.sh`

## How It Works

A Ruby script runs every 5 minutes via systemd timer. Each run:

1. Fetches `http://<ratgdo-ip>/status.json`
2. If the door is open and has been for longer than the threshold (default 15 minutes), sends a push notification
3. Otherwise exits silently

No state files, no gems, no database.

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
