# Unreachable-ratgdo Notification Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Send a push notification and log a warning when the ratgdo device is unreachable, after in-run retries, every run while it stays down.

**Architecture:** Broaden the existing `fetch_status` retry loop to cover network errors, then catch a persistent network failure in `check` — log to stderr and send a default-priority ntfy alert — instead of letting it propagate. A shared `post_ntfy` helper backs both the existing door-open alert and the new unreachable alert. Fully stateless; no new dependencies.

**Tech Stack:** Ruby (stdlib only: `net/http`, `json`, `uri`), minitest + webmock + VCR for tests, systemd/journald for log capture.

## Global Constraints

- Stdlib only — no new gems (`net/http`, `json`, `uri`).
- Ruby 3.3+.
- Stateless — no state files, no failure counters.
- Logging is `$stderr.puts` only — journald captures it; no logger library, log file, or config.
- ntfy POST failures must still propagate (not be swallowed by the unreachable handling).
- Tests use `retry_delay: 0`.

---

### Task 1: Extract shared `post_ntfy` helper (pure refactor)

Refactor the ntfy POST out of `send_notification` into a reusable helper. Behavior is unchanged, so the existing test suite stays green — this task adds no new test.

**Files:**
- Modify: `lib/garage_door_monitor.rb:47-60`

**Interfaces:**
- Produces: private `post_ntfy(title:, priority:, tags:, body:)` — sends an ntfy POST to `#{@ntfy_url}/#{@ntfy_topic}`, sets `Title`/`Priority`/`Tags` headers and the body, and prints the existing `WARNING: ntfy responded ...` line on non-success. Does **not** rescue network errors (they propagate).

- [ ] **Step 1: Replace `send_notification` with a thin caller plus the new helper**

In `lib/garage_door_monitor.rb`, replace the current `send_notification` method (lines 47-60) with:

```ruby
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
```

- [ ] **Step 2: Run the full suite to verify the refactor is behavior-preserving**

Run: `bundle exec rake test`
Expected: PASS — all existing tests green (the door-open and ntfy-failure tests exercise `post_ntfy` unchanged).

- [ ] **Step 3: Commit**

```bash
git add lib/garage_door_monitor.rb
git commit -m "refactor: extract shared post_ntfy helper"
```

---

### Task 2: Notify and log when the ratgdo is unreachable

Broaden retries to network errors, and on a persistent network failure log to stderr and send a default-priority alert, returning a new `:unreachable` result.

**Files:**
- Modify: `lib/garage_door_monitor.rb` (add `NETWORK_ERRORS` constant, update `check`, update `fetch_status` rescue, add `send_unreachable_notification`)
- Modify: `bin/check_garage_door.rb:15-20` (add `:unreachable` case)
- Test: `test/garage_door_monitor_test.rb`

**Interfaces:**
- Consumes: `post_ntfy(title:, priority:, tags:, body:)` from Task 1.
- Produces:
  - `NETWORK_ERRORS` — frozen array of the network exception classes.
  - `check` returns `:unreachable` (in addition to existing `:ok` / `:notified`) when the device can't be reached after retries.
  - private `send_unreachable_notification` — posts title "Garage Door Monitor", priority "default", tag "warning", body `"Cannot reach ratgdo at #{@ratgdo_ip}"`.

- [ ] **Step 1: Update the existing unreachable test to expect a notification**

In `test/garage_door_monitor_test.rb`, replace `test_ratgdo_unreachable_raises_error` with:

```ruby
  def test_ratgdo_unreachable_sends_notification
    WebMock.stub_request(:get, "http://10.0.0.166/status.json")
           .to_raise(Errno::ECONNREFUSED)
    ntfy = WebMock.stub_request(:post, "https://ntfy.sh/test-garage-topic")
                  .to_return(status: 200, body: "{}")

    result = @monitor.check

    assert_equal :unreachable, result
    assert_requested(ntfy)
  end
```

- [ ] **Step 2: Add the recovery (transient blip) test**

Add this test to `test/garage_door_monitor_test.rb`:

```ruby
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
```

- [ ] **Step 3: Run both tests to verify they fail**

Run: `bundle exec ruby -Itest test/garage_door_monitor_test.rb -n "/unreachable_sends|transient_network/"`
Expected: FAIL — `test_ratgdo_unreachable_sends_notification` raises `Errno::ECONNREFUSED` (not yet handled); `test_transient_network_error_recovers_without_alert` also raises (network errors not yet retried).

- [ ] **Step 4: Add the `NETWORK_ERRORS` constant**

In `lib/garage_door_monitor.rb`, after the `DEFAULT_NTFY_URL` constant (line 9), add:

```ruby
  NETWORK_ERRORS = [
    Errno::ECONNREFUSED,
    Errno::EHOSTUNREACH,
    Errno::ETIMEDOUT,
    Net::OpenTimeout,
    Net::ReadTimeout,
    SocketError
  ].freeze
```

- [ ] **Step 5: Handle the unreachable case in `check`**

Replace the body of `check` (currently lines 19-27) so the `fetch_status` call is wrapped:

```ruby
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
```

(Note: `send_unreachable_notification` is called inside the `rescue`; a network error it raises — ntfy also down — is *not* recaptured by this rescue and propagates, as required.)

- [ ] **Step 6: Add network errors to the `fetch_status` retry loop**

In `fetch_status`, change the rescue line (currently `rescue JSON::ParserError`) to:

```ruby
    rescue JSON::ParserError, *NETWORK_ERRORS
```

- [ ] **Step 7: Add `send_unreachable_notification`**

In `lib/garage_door_monitor.rb`, add this private method next to `send_notification`:

```ruby
  def send_unreachable_notification
    post_ntfy(
      title: "Garage Door Monitor",
      priority: "default",
      tags: "warning",
      body: "Cannot reach ratgdo at #{@ratgdo_ip}"
    )
  end
```

- [ ] **Step 8: Add the `:unreachable` case to the CLI**

In `bin/check_garage_door.rb`, update the result `case` (lines 15-20) to:

```ruby
  case result
  when :notified
    $stdout.puts "Notification sent"
  when :unreachable
    $stdout.puts "Unreachable notification sent"
  when :ok
    $stdout.puts "Door OK"
  end
```

- [ ] **Step 9: Run the full suite**

Run: `bundle exec rake test`
Expected: PASS — the two new/updated tests pass, and `test_ntfy_unreachable_raises_error` still passes (a failing ntfy POST with a reachable ratgdo still propagates).

- [ ] **Step 10: Commit**

```bash
git add lib/garage_door_monitor.rb bin/check_garage_door.rb test/garage_door_monitor_test.rb
git commit -m "feat: notify and log when ratgdo is unreachable"
```

---

### Task 3: Document the unreachable behavior

**Files:**
- Modify: `README.md` ("How It Works" section)

- [ ] **Step 1: Update "How It Works"**

In `README.md`, under "How It Works", change the numbered list so it reads:

```markdown
1. Fetches `http://<ratgdo-ip>/status.json` (retrying a few times on a network error)
2. If the door is open and has been for longer than the threshold (default 15 minutes), sends a push notification
3. If the ratgdo can't be reached after retries, logs a warning to the journal and sends a default-priority notification — repeating every run until it's reachable again
4. Otherwise exits silently
```

- [ ] **Step 2: Commit**

```bash
git add README.md
git commit -m "docs: document unreachable-ratgdo notification"
```

---

## Self-Review

**Spec coverage:**
- In-run retries → Task 2 Steps 4, 6 (`NETWORK_ERRORS` in the `fetch_status` retry loop). ✓
- Notify on persistent failure → Task 2 Steps 5, 7. ✓
- Default priority → Task 2 Step 7 (`priority: "default"`). ✓
- Every run / stateless → no state introduced; `check` re-runs per invocation. ✓
- stderr/journald log line → Task 2 Step 5. ✓
- "What counts as unreachable" exception list → Task 2 Step 4. ✓
- JSON-parse path unchanged / other errors propagate → Task 2 Step 6 keeps `JSON::ParserError` re-raising after 3 attempts; `check` only rescues `NETWORK_ERRORS`. ✓
- `post_ntfy` shared helper, ntfy failures propagate → Task 1; verified by `test_ntfy_unreachable_raises_error` in Task 2 Step 9. ✓
- `bin` `:unreachable` case, exit 0 → Task 2 Step 8 (handled result, no raise). ✓
- README → Task 3. ✓
- Test: unreachable sends notification → Task 2 Step 1. ✓
- Test: recovery, no alert → Task 2 Step 2. ✓
- Test: ntfy failure still propagates → unchanged, run in Task 2 Step 9. ✓

**Placeholder scan:** No TBD/TODO; every code step shows full code. ✓

**Type consistency:** `post_ntfy(title:, priority:, tags:, body:)` defined in Task 1 and called identically in `send_notification` (Task 1) and `send_unreachable_notification` (Task 2 Step 7). `NETWORK_ERRORS` defined once (Task 2 Step 4) and referenced in `check` (Step 5) and `fetch_status` (Step 6). Result symbol `:unreachable` consistent across `check`, the test, and `bin`. ✓
