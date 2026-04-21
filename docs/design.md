# Garage Door Monitor — Design

## Overview

A stateless Ruby script that runs every 5 minutes via systemd timer on an Ubuntu 24.04 box. It queries a ratgdo (homekit-ratgdo firmware v2.1.4) device's JSON API to check if the garage door has been open for more than 15 minutes, and sends push notifications via ntfy until the door is closed.

## Architecture

Each invocation is fully stateless:

1. `GET http://<ratgdo-ip>/status.json` — parse JSON response
2. If `garageDoorState != "Open"` — exit silently
3. If `doorUpdateAt < 900_000` (under 15 min in ms) — exit silently
4. Otherwise — POST to `https://ntfy.sh/<topic>` with alert message

No state file, no gems, no database.

## ratgdo API

The homekit-ratgdo firmware exposes a JSON endpoint at `/status.json`.

Key fields:

| Field | Type | Description |
|-------|------|-------------|
| `garageDoorState` | String | "Open", "Closed", "Opening", "Closing", "Stopped" |
| `doorUpdateAt` | Integer | Elapsed milliseconds since last door state change |
| `doorOpenAt` | Integer | Elapsed milliseconds since door last opened |
| `doorCloseAt` | Integer | Elapsed milliseconds since door last closed |
| `upTime` | Integer | Device uptime in milliseconds |

**Note:** `doorUpdateAt` appears to represent elapsed ms since the event (empirically verified against the web UI timestamps). If it turns out to be uptime-at-event, compute `upTime - doorUpdateAt` instead.

## Project Structure

```
garage-door-monitor/
├── bin/
│   └── check_garage_door.rb        # the script
├── config/
│   └── garage_door_monitor.env     # RATGDO_IP, NTFY_TOPIC
├── systemd/
│   ├── garage-door-monitor.service # oneshot service
│   └── garage-door-monitor.timer   # 5-minute timer
├── test/
│   ├── test_helper.rb              # VCR + minitest setup
│   ├── check_garage_door_test.rb   # unit tests
│   └── cassettes/                  # VCR recorded HTTP interactions
│       ├── door_closed.yml
│       ├── door_open_under_15min.yml
│       ├── door_open_over_15min.yml
│       └── ratgdo_unreachable.yml
├── Gemfile                         # test-only deps: vcr, webmock
├── deploy.sh                       # deployment script
├── docs/
│   └── design.md                   # this file
└── README.md
```

## Script Details

- **Ruby 4.0.2** via rbenv
- stdlib only: `net/http`, `json`, `uri`
- Config via environment variables: `RATGDO_IP`, `NTFY_TOPIC`
- Computes open duration: `doorUpdateAt / 60_000` to get minutes
- ntfy notification uses `priority: high` and `tags: rotating_light`

## Notification Behavior

- Door closed or open < 15 min: no notification, exit 0
- Door open >= 15 min: sends push notification
- Reminders every 5 minutes (natural consequence of the timer interval) until door is closed
- Message includes actual duration, e.g., "Garage door has been open for 23 minutes"

## Error Handling

- ratgdo unreachable: logs to stderr, exits non-zero (captured in journald), no notification sent (avoids false alarms)
- ntfy unreachable: logs to stderr, exits non-zero (next 5-min run retries naturally)

## Deployment

Target: Ubuntu 24.04 box at `10.0.0.118` with Ruby 4.0.2 via rbenv.

A `deploy.sh` script automates deployment via SSH to `ilia@10.0.0.118`:

1. Copies project files to `~/devel/garage-door-monitor/` on the remote box via `rsync`
2. Installs systemd user units by symlinking into `~/.config/systemd/user/`
3. Reloads systemd daemon and enables/starts the timer
4. Prints status and recent logs for verification

The script is idempotent — safe to re-run after code changes to redeploy.

## Testing

**Framework:** minitest (stdlib) + VCR + webmock for HTTP recording/replay.

**Gemfile** includes test-only dependencies — the script itself remains stdlib-only.

**VCR cassettes** record real HTTP interactions with both ratgdo and ntfy:

| Cassette | Scenario | Expected |
|----------|----------|----------|
| `door_closed.yml` | `garageDoorState: "Closed"` | No ntfy call, exit 0 |
| `door_open_under_15min.yml` | Door open, `doorUpdateAt` < 900,000 ms | No ntfy call, exit 0 |
| `door_open_over_15min.yml` | Door open, `doorUpdateAt` >= 900,000 ms | ntfy POST sent, exit 0 |
| `ratgdo_unreachable.yml` | Connection refused / timeout | No ntfy call, exit non-zero |

**Additional test cases** (using modified cassette data or webmock stubs):
- Door in transitional states ("Opening", "Closing", "Stopped") — treated as not-open, no notification
- ntfy POST fails after ratgdo reports open > 15 min — exit non-zero
- Notification message includes correct duration in minutes

**Manual smoke test** after deployment:
- Run script with door closed → no notification
- Open door, wait 15+ min (or temporarily lower threshold) → verify push received
- Verify repeated notifications every 5 min
- Disconnect ratgdo from network → verify no false alarm

## ntfy Setup

1. Install ntfy app on iPhone (free, App Store)
2. Subscribe to a private topic (use a hard-to-guess name)
3. Set topic name in `config/garage_door_monitor.env`
