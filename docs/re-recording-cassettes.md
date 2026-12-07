# Re-recording VCR cassettes after a firmware bump

The tests in `test/garage_door_monitor_test.rb` replay saved HTTP responses from
`test/cassettes/`. Those responses were captured from the live ratgdo device, so
they carry a specific `firmwareVersion` and the exact JSON shape that firmware
emits. When the ratgdo firmware is upgraded (e.g. `2.1.4` → `2.2.0`), the payload
gains, drops, or renames fields, and the cassettes drift from reality.

Re-record the cassettes so the fixtures match the firmware the device is actually
running.

## When to do this

- After flashing/OTA-updating the ratgdo to a new firmware version.
- When `grep firmwareVersion test/cassettes/*.yml` no longer matches the version
  reported at `http://<ratgdo-ip>/status.json`.

## Prerequisites

- The ratgdo is powered on and reachable on the LAN (default `10.0.0.166`).
- Docker is running. **Use Docker** — macOS blocks Ruby processes from the local
  network, so recording directly with `ruby` on the host fails even though `curl`
  works. The container is not subject to that restriction.
- Physical access to the garage door (some cassettes require specific door states).

## The four cassettes and their required door state

| Cassette                      | Physical state to record in                              |
| ----------------------------- | -------------------------------------------------------- |
| `door_closed`                 | Door fully **closed**                                    |
| `door_opening`                | Door **mid-travel** (press open, catch it while moving)  |
| `door_open_under_15min`       | Door **open**, opened **less than 15 min** ago           |
| `door_open_over_15min`        | Door **open**, opened **more than 15 min** ago           |

The monitor's alert logic keys off `garageDoorState` and `doorUpdateAt`
(milliseconds since the last state change), so the "under/over 15 min" cassettes
must genuinely differ in how long the door has been open. `doorUpdateAt` counts
from the device's uptime, not wall-clock — leave the door open long enough that
`doorUpdateAt` crosses `15 * 60_000 = 900000` ms for the "over" cassette.

## Recording a single cassette

Put the door in the required state, then run (swap the cassette name and
`ratgdo_ip` as needed):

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

`record: :all` overwrites the existing cassette with a fresh capture.
`docker-compose.yml` mounts `./test/cassettes` into the container, so the new
file lands directly on the host.

Repeat for each cassette, changing both the `VCR.use_cassette("…")` name and the
door's physical state to match the table above.

> The `door_open_over_15min` and `door_open_under_15min` cassettes both hit
> `status.json` while the door is open; the only difference is elapsed time.
> The `door_opening` capture is timing-sensitive — trigger the door and run the
> command within its travel window (~10–13 s).

## Sanitization is automatic

The `before_record` hook in `test/test_helper.rb` scrubs sensitive fields
(`deviceName`, `macAddress`, `wifiSSID`, `wifiBSSID`, `accessoryID`, `qrPayload`)
before anything is written to disk. You do **not** need to redact by hand, but do
confirm no real secrets slipped through (see verification below).

## Verify

1. Confirm the new firmware version is captured:

   ```
   grep -o '"firmwareVersion":"[^"]*"' test/cassettes/*.yml
   ```

   Every cassette should show the new version.

2. Confirm sanitization held — none of these should reveal real values:

   ```
   grep -oE '"(macAddress|wifiSSID|wifiBSSID|accessoryID|qrPayload)":"[^"]*"' test/cassettes/*.yml
   ```

   They should all show the placeholder values from `SANITIZE_FIELDS`.

3. Confirm each cassette still drives the expected outcome:

   ```
   bundle exec rake test
   ```

   `record: :none` is the default in the test suite, so the run replays only the
   freshly recorded cassettes. Green means the new firmware's payload still
   produces closed → `:ok`, opening → `:ok`, open-under → `:ok`, and
   open-over → `:notified`.

4. Review the diff (`git diff test/cassettes/`) before committing so unexpected
   field changes in the new firmware are a deliberate, reviewed choice.

## Commit

Commit the regenerated cassettes together with a note of the firmware version, e.g.:

```
test: re-record cassettes for ratgdo firmware 2.2.0
```
