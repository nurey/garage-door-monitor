# Notify When ratgdo Is Unreachable

## Problem

When the ratgdo device can't be reached (powered off, rebooting, network
down, wrong IP), the current `check` raises a network error that
`bin/check_garage_door.rb` catches, logs to stderr as `ERROR:`, and exits 1.
No push notification is sent, so a silently-offline device looks the same as
"door is fine" from the phone's perspective. We want to be notified — and to
have the failure logged — when the device is unreachable.

## Behavior

When a check cannot reach the ratgdo:

1. Retry a few times within the same run (the existing 3-attempt retry loop,
   `@retry_delay` between attempts).
2. If still unreachable after retries, write a warning line to stderr and send
   a push notification.
3. Repeat on every run (every 5 minutes) while the device stays down.

The alert is sent at **default ntfy priority** (not the door-open alert's
`high`), so a long outage is visible but not as intrusive as the door-open
nags.

This stays fully **stateless** — no failure counters, no state files —
consistent with the project's existing design. False alarms from brief
network blips are absorbed by the in-run retries, not by cross-run state.

### What counts as "unreachable"

Network-level failures that mean the device isn't responding:

- `Errno::ECONNREFUSED`
- `Errno::EHOSTUNREACH`
- `Errno::ETIMEDOUT`
- `Net::OpenTimeout`
- `Net::ReadTimeout`
- `SocketError`

A successful HTTP response with an unparseable body is a *different* failure
and keeps its existing behavior (the `JSON::ParserError` retry path, which
re-raises after 3 attempts). Unexpected errors still propagate to `bin`'s
top-level rescue and exit 1 — those are bugs, not "device offline".

### Logging

systemd's journald automatically captures stdout/stderr from the oneshot
service, so logging here means one stderr line — no logger library, log file,
or config. When the device is unreachable after retries, write:

```
WARNING: ratgdo unreachable at <ip>: <underlying error message>
```

The underlying exception message (e.g. "Connection refused", "execution
expired") is included so `journalctl --user -u <unit>` shows *why* it was
unreachable. This is the same `$stderr.puts` mechanism the code already uses;
the reason it isn't logged today is that the error gets caught and converted
to a handled `:unreachable` result instead of propagating to `bin`'s `ERROR:`
line, so we add the stderr line at the new catch site.

## Code Changes

### `lib/garage_door_monitor.rb`

1. **Broaden the retry loop in `fetch_status`.** It currently rescues only
   `JSON::ParserError`. Add the network errors listed above to the same retry
   block (3 attempts, `sleep @retry_delay` between). After exhausting
   attempts it re-raises, as today. A short constant or array can hold the
   network exception classes for readability.

2. **Handle the unreachable case in `check`.** Wrap only the `fetch_status`
   call in a rescue for the network errors. On a persistent network failure:
   write the stderr warning line, call `send_unreachable_notification`, and
   return a new `:unreachable` result instead of letting the error propagate.
   The rescue wraps *only* `fetch_status` — not the notification send — so a
   failing ntfy POST is not swallowed (see below).

3. **Add `send_unreachable_notification`.** Mirrors `send_notification` but
   with: title "Garage Door Monitor", default priority (omit the `Priority`
   header, or set it to `default`), tag `warning`, body
   `"Cannot reach ratgdo at <ip>"`.

4. **Extract a shared `post_ntfy` helper.** Refactor the common ntfy POST out
   of `send_notification` into a private
   `post_ntfy(title:, priority:, tags:, body:)` so both notification methods
   share one code path (including the existing
   `WARNING: ntfy responded ...` non-success check). This helper must keep
   *not* rescuing network errors, so a failing ntfy POST still propagates —
   preserving existing behavior.

### `bin/check_garage_door.rb`

Add a `when :unreachable` branch to the result `case` that prints
`"Unreachable notification sent"` to stdout. This is a handled condition, so
the process exits 0 (the top-level `rescue` / exit 1 path is reserved for
genuinely unexpected errors).

### `README.md`

Update "How It Works" to describe the unreachable case: after retrying, if the
ratgdo can't be reached, a default-priority notification is sent and a warning
is logged to the journal, repeating every run until the device is reachable
again.

## Tests (`test/garage_door_monitor_test.rb`)

Use `retry_delay: 0` as the existing tests do.

1. **Change `test_ratgdo_unreachable_raises_error`.** It currently asserts
   `check` raises `Errno::ECONNREFUSED`. Update it: stub the `GET` to raise a
   connection error on all attempts, stub the ntfy `POST` to succeed, assert
   `check` returns `:unreachable`, and assert the ntfy POST was made (e.g.
   `assert_requested`). Rename to reflect the new behavior (e.g.
   `test_ratgdo_unreachable_sends_notification`).

2. **Add a recovery test.** Stub the `GET` to raise a network error on the
   first attempt then return a valid closed-door status body, stub the ntfy
   `POST` to succeed. Assert `check` returns `:ok` (the retry absorbed the
   blip) and assert that **no** ntfy POST was made (`assert_not_requested`) —
   confirming no unreachable alert fired.

3. **Keep `test_ntfy_unreachable_raises_error` passing.** A failing ntfy POST
   (with a reachable ratgdo) must still propagate the error. The `post_ntfy`
   refactor must not rescue network errors, so this test is unchanged.

## Out of Scope (YAGNI)

- Consecutive-failure tracking or any state file.
- A "back online" / recovery notification.
- Configurable retry count or per-error-type tuning.
- Any logging library, log file, or log-level config — stderr + journald is
  the logging story.
