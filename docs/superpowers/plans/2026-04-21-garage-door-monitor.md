# Garage Door Monitor Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build a Ruby script that monitors a ratgdo garage door opener via its JSON API and sends ntfy push notifications when the door has been open for more than 15 minutes.

**Architecture:** Stateless Ruby script executed every 5 minutes by a systemd timer on Ubuntu 24.04. Each run fetches `/status.json` from the ratgdo device, evaluates whether the door has been open past the threshold, and POSTs to ntfy.sh if so. No state files, no gems at runtime.

**Tech Stack:** Ruby 4.0.2 (stdlib only: `net/http`, `json`, `uri`), systemd timer, minitest + VCR + webmock for tests.

---

## File Map

| File | Responsibility |
|------|----------------|
| `lib/garage_door_monitor.rb` | Core logic: fetch ratgdo status, evaluate threshold, send ntfy notification |
| `bin/check_garage_door.rb` | CLI entrypoint: reads env vars, calls `GarageDoorMonitor.check`, handles exit codes |
| `config/garage_door_monitor.env` | Environment config template: `RATGDO_IP`, `NTFY_TOPIC` |
| `systemd/garage-door-monitor.service` | systemd oneshot unit |
| `systemd/garage-door-monitor.timer` | systemd 5-minute timer |
| `deploy.sh` | Deployment script: rsync + systemd setup via SSH |
| `Gemfile` | Test-only dependencies: minitest, vcr, webmock |
| `test/test_helper.rb` | VCR + webmock + minitest configuration |
| `test/garage_door_monitor_test.rb` | All unit tests |
| `test/cassettes/*.yml` | VCR-recorded HTTP cassettes |
| `Rakefile` | Default task runs tests |

**Design note:** The spec lists `bin/check_garage_door.rb` as the script. We split the logic into `lib/garage_door_monitor.rb` (testable class) and `bin/check_garage_door.rb` (thin CLI wrapper) so tests can exercise the logic without shelling out.

---

### Task 1: Project Skeleton and Gemfile

**Files:**
- Create: `Gemfile`
- Create: `Rakefile`
- Create: `.ruby-version`

- [ ] **Step 1: Initialize git repo**

```bash
cd /Users/ilia/Devel/garage-door-monitor
git init
```

- [ ] **Step 2: Create `.ruby-version`**

Create `.ruby-version`:
```
4.0.2
```

- [ ] **Step 3: Create `Gemfile`**

```ruby
# frozen_string_literal: true

source "https://rubygems.org"

group :test do
  gem "minitest"
  gem "vcr"
  gem "webmock"
end
```

- [ ] **Step 4: Create `Rakefile`**

```ruby
# frozen_string_literal: true

require "rake/testtask"

Rake::TestTask.new(:test) do |t|
  t.libs << "test" << "lib"
  t.pattern = "test/**/*_test.rb"
end

task default: :test
```

- [ ] **Step 5: Run bundle install**

```bash
bundle install
```

Expected: Gemfile.lock created, gems installed successfully.

- [ ] **Step 6: Commit**

```bash
git add .ruby-version Gemfile Gemfile.lock Rakefile docs/
git commit -m "chore: project skeleton with Gemfile and Rakefile"
```

---

### Task 2: Core Logic — GarageDoorMonitor Class (TDD)

**Files:**
- Create: `lib/garage_door_monitor.rb`
- Create: `test/test_helper.rb`
- Create: `test/garage_door_monitor_test.rb`
- Create: `test/cassettes/` (directory)

#### Step group A: Test setup and first test (door closed)

- [ ] **Step 1: Create `test/test_helper.rb`**

```ruby
# frozen_string_literal: true

require "bundler/setup"
require "minitest/autorun"
require "vcr"
require "webmock/minitest"
require_relative "../lib/garage_door_monitor"

VCR.configure do |config|
  config.cassette_library_dir = "test/cassettes"
  config.hook_into :webmock
  config.default_cassette_options = { record: :none }
end
```

- [ ] **Step 2: Create VCR cassette `test/cassettes/door_closed.yml`**

This is a hand-crafted cassette with a ratgdo JSON response where `garageDoorState` is `"Closed"`:

```yaml
---
http_interactions:
- request:
    method: get
    uri: http://10.0.0.166/status.json
    body:
      encoding: US-ASCII
      string: ''
    headers:
      Accept-Encoding:
      - gzip;q=1.0,deflate;q=0.6,identity;q=0.3
      Accept:
      - "*/*"
      User-Agent:
      - Ruby
  response:
    status:
      code: 200
      message: OK
    headers:
      Content-Type:
      - application/json
    body:
      encoding: UTF-8
      string: '{"garageDoorState":"Closed","doorUpdateAt":1423054,"doorOpenAt":4666973,"doorCloseAt":1423054,"upTime":841679381}'
  recorded_at: Mon, 21 Apr 2026 14:00:00 GMT
recorded_with: VCR 6.0.0
```

- [ ] **Step 3: Write first failing test — door closed, no notification**

Create `test/garage_door_monitor_test.rb`:

```ruby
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
end
```

- [ ] **Step 4: Run test to verify it fails**

```bash
bundle exec rake test
```

Expected: FAIL — `GarageDoorMonitor` class not defined.

- [ ] **Step 5: Create `lib/garage_door_monitor.rb` with minimal implementation**

```ruby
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
    response = Net::HTTP.get_response(uri)
    JSON.parse(response.body)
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
```

- [ ] **Step 6: Run test to verify it passes**

```bash
bundle exec rake test
```

Expected: 1 test, 1 assertion, PASS. The door is closed so `check` returns `:ok` without hitting ntfy.

- [ ] **Step 7: Commit**

```bash
git add lib/ test/
git commit -m "feat: GarageDoorMonitor class with door-closed test"
```

#### Step group B: Door open over 15 min — notification sent

- [ ] **Step 8: Create VCR cassette `test/cassettes/door_open_over_15min.yml`**

This cassette includes both the ratgdo GET (door open, 23 min) and the ntfy POST response:

```yaml
---
http_interactions:
- request:
    method: get
    uri: http://10.0.0.166/status.json
    body:
      encoding: US-ASCII
      string: ''
    headers:
      Accept-Encoding:
      - gzip;q=1.0,deflate;q=0.6,identity;q=0.3
      Accept:
      - "*/*"
      User-Agent:
      - Ruby
  response:
    status:
      code: 200
      message: OK
    headers:
      Content-Type:
      - application/json
    body:
      encoding: UTF-8
      string: '{"garageDoorState":"Open","doorUpdateAt":1380000,"doorOpenAt":1380000,"doorCloseAt":9999999,"upTime":841679381}'
  recorded_at: Mon, 21 Apr 2026 14:00:00 GMT
- request:
    method: post
    uri: https://ntfy.sh/test-garage-topic
    body:
      encoding: UTF-8
      string: Garage door has been open for 23 minutes
    headers:
      Title:
      - Garage Door Alert
      Priority:
      - high
      Tags:
      - rotating_light
      Accept-Encoding:
      - gzip;q=1.0,deflate;q=0.6,identity;q=0.3
      Accept:
      - "*/*"
      User-Agent:
      - Ruby
  response:
    status:
      code: 200
      message: OK
    headers:
      Content-Type:
      - application/json
    body:
      encoding: UTF-8
      string: '{"id":"abc123","time":1713708000,"expires":1713751200,"event":"message","topic":"test-garage-topic"}'
  recorded_at: Mon, 21 Apr 2026 14:00:00 GMT
recorded_with: VCR 6.0.0
```

- [ ] **Step 9: Write failing test — door open over 15 min sends notification**

Add to `test/garage_door_monitor_test.rb`:

```ruby
def test_door_open_over_15min_sends_notification
  VCR.use_cassette("door_open_over_15min") do
    result = @monitor.check
    assert_equal :notified, result
  end
end
```

- [ ] **Step 10: Run test to verify it passes**

```bash
bundle exec rake test
```

Expected: 2 tests, 2 assertions, PASS. The cassette has `doorUpdateAt: 1380000` (23 min) and `garageDoorState: "Open"`, so the monitor sends the ntfy POST (matched by the cassette).

- [ ] **Step 11: Commit**

```bash
git add test/
git commit -m "test: door open over 15min triggers notification"
```

#### Step group C: Door open under 15 min — no notification

- [ ] **Step 12: Create VCR cassette `test/cassettes/door_open_under_15min.yml`**

```yaml
---
http_interactions:
- request:
    method: get
    uri: http://10.0.0.166/status.json
    body:
      encoding: US-ASCII
      string: ''
    headers:
      Accept-Encoding:
      - gzip;q=1.0,deflate;q=0.6,identity;q=0.3
      Accept:
      - "*/*"
      User-Agent:
      - Ruby
  response:
    status:
      code: 200
      message: OK
    headers:
      Content-Type:
      - application/json
    body:
      encoding: UTF-8
      string: '{"garageDoorState":"Open","doorUpdateAt":600000,"doorOpenAt":600000,"doorCloseAt":9999999,"upTime":841679381}'
  recorded_at: Mon, 21 Apr 2026 14:00:00 GMT
recorded_with: VCR 6.0.0
```

- [ ] **Step 13: Write failing test — door open under 15 min, no notification**

Add to `test/garage_door_monitor_test.rb`:

```ruby
def test_door_open_under_15min_no_notification
  VCR.use_cassette("door_open_under_15min") do
    result = @monitor.check
    assert_equal :ok, result
  end
end
```

- [ ] **Step 14: Run test to verify it passes**

```bash
bundle exec rake test
```

Expected: 3 tests, 3 assertions, PASS.

- [ ] **Step 15: Commit**

```bash
git add test/
git commit -m "test: door open under 15min does not notify"
```

#### Step group D: Transitional states — no notification

- [ ] **Step 16: Create VCR cassette `test/cassettes/door_opening.yml`**

```yaml
---
http_interactions:
- request:
    method: get
    uri: http://10.0.0.166/status.json
    body:
      encoding: US-ASCII
      string: ''
    headers:
      Accept-Encoding:
      - gzip;q=1.0,deflate;q=0.6,identity;q=0.3
      Accept:
      - "*/*"
      User-Agent:
      - Ruby
  response:
    status:
      code: 200
      message: OK
    headers:
      Content-Type:
      - application/json
    body:
      encoding: UTF-8
      string: '{"garageDoorState":"Opening","doorUpdateAt":2000000,"doorOpenAt":2000000,"doorCloseAt":9999999,"upTime":841679381}'
  recorded_at: Mon, 21 Apr 2026 14:00:00 GMT
recorded_with: VCR 6.0.0
```

- [ ] **Step 17: Write tests for transitional states**

Add to `test/garage_door_monitor_test.rb`:

```ruby
def test_door_opening_no_notification
  VCR.use_cassette("door_opening") do
    result = @monitor.check
    assert_equal :ok, result
  end
end
```

- [ ] **Step 18: Run tests**

```bash
bundle exec rake test
```

Expected: 4 tests, 4 assertions, PASS.

- [ ] **Step 19: Commit**

```bash
git add test/
git commit -m "test: transitional door states do not trigger notification"
```

#### Step group E: Error handling — ratgdo unreachable

- [ ] **Step 20: Write failing test — ratgdo unreachable raises error**

Add to `test/garage_door_monitor_test.rb`:

```ruby
def test_ratgdo_unreachable_raises_error
  WebMock.stub_request(:get, "http://10.0.0.166/status.json")
         .to_raise(Errno::ECONNREFUSED)

  assert_raises(Errno::ECONNREFUSED) do
    @monitor.check
  end
end
```

- [ ] **Step 21: Run test to verify it passes**

```bash
bundle exec rake test
```

Expected: 5 tests, 5 assertions, PASS. The `fetch_status` method uses `Net::HTTP.get_response` which raises on connection refused, and we don't rescue it — the caller (the CLI wrapper) handles the exit code.

- [ ] **Step 22: Commit**

```bash
git add test/
git commit -m "test: ratgdo unreachable propagates exception"
```

#### Step group F: Error handling — ntfy unreachable

- [ ] **Step 23: Write failing test — ntfy failure raises error**

Add to `test/garage_door_monitor_test.rb`:

```ruby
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
```

- [ ] **Step 24: Run test to verify it passes**

```bash
bundle exec rake test
```

Expected: 6 tests, 6 assertions, PASS.

- [ ] **Step 25: Commit**

```bash
git add test/
git commit -m "test: ntfy unreachable propagates exception"
```

#### Step group G: Notification message content

- [ ] **Step 26: Write test — notification message includes correct duration**

Add to `test/garage_door_monitor_test.rb`:

```ruby
def test_notification_message_includes_duration
  WebMock.stub_request(:get, "http://10.0.0.166/status.json")
         .to_return(
           status: 200,
           body: '{"garageDoorState":"Open","doorUpdateAt":2700000,"doorOpenAt":2700000,"doorCloseAt":9999999,"upTime":841679381}',
           headers: { "Content-Type" => "application/json" }
         )
  ntfy_stub = WebMock.stub_request(:post, "https://ntfy.sh/test-garage-topic")
                     .to_return(status: 200, body: '{}')

  @monitor.check

  assert_requested(ntfy_stub) { |req|
    req.body == "Garage door has been open for 45 minutes"
  }
end
```

- [ ] **Step 27: Run test to verify it passes**

```bash
bundle exec rake test
```

Expected: 7 tests, 7 assertions, PASS. `doorUpdateAt: 2700000` ms = 45 minutes.

- [ ] **Step 28: Commit**

```bash
git add test/
git commit -m "test: notification message includes correct duration in minutes"
```

---

### Task 3: CLI Entrypoint

**Files:**
- Create: `bin/check_garage_door.rb`
- Create: `config/garage_door_monitor.env`

- [ ] **Step 1: Create `config/garage_door_monitor.env`**

```bash
RATGDO_IP=10.0.0.166
NTFY_TOPIC=CHANGE_ME_TO_YOUR_SECRET_TOPIC
```

- [ ] **Step 2: Create `bin/check_garage_door.rb`**

```ruby
#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative "../lib/garage_door_monitor"

ratgdo_ip = ENV.fetch("RATGDO_IP")
ntfy_topic = ENV.fetch("NTFY_TOPIC")

monitor = GarageDoorMonitor.new(ratgdo_ip: ratgdo_ip, ntfy_topic: ntfy_topic)
result = monitor.check

case result
when :notified
  $stdout.puts "Notification sent"
when :ok
  $stdout.puts "Door OK"
end
rescue => e
  $stderr.puts "ERROR: #{e.message}"
  exit 1
```

- [ ] **Step 3: Make it executable**

```bash
chmod +x bin/check_garage_door.rb
```

- [ ] **Step 4: Commit**

```bash
git add bin/ config/
git commit -m "feat: CLI entrypoint and env config template"
```

---

### Task 4: systemd Units

**Files:**
- Create: `systemd/garage-door-monitor.service`
- Create: `systemd/garage-door-monitor.timer`

- [ ] **Step 1: Create `systemd/garage-door-monitor.service`**

```ini
[Unit]
Description=Check garage door status and notify if open too long

[Service]
Type=oneshot
EnvironmentFile=%h/devel/garage-door-monitor/config/garage_door_monitor.env
ExecStart=%h/.rbenv/shims/ruby %h/devel/garage-door-monitor/bin/check_garage_door.rb
```

- [ ] **Step 2: Create `systemd/garage-door-monitor.timer`**

```ini
[Unit]
Description=Check garage door every 5 minutes

[Timer]
OnBootSec=1min
OnUnitActiveSec=5min
AccuracySec=30s

[Install]
WantedBy=timers.target
```

- [ ] **Step 3: Commit**

```bash
git add systemd/
git commit -m "feat: systemd service and timer units"
```

---

### Task 5: Deploy Script

**Files:**
- Create: `deploy.sh`

- [ ] **Step 1: Create `deploy.sh`**

```bash
#!/usr/bin/env bash
set -euo pipefail

REMOTE_USER="ilia"
REMOTE_HOST="10.0.0.118"
REMOTE_DIR="devel/garage-door-monitor"
REMOTE="${REMOTE_USER}@${REMOTE_HOST}"

echo "==> Syncing files to ${REMOTE}:~/${REMOTE_DIR}/"
rsync -avz --exclude '.git' --exclude 'test/' --exclude 'Gemfile*' --exclude 'Rakefile' --exclude '.bundle' \
  "$(dirname "$0")/" "${REMOTE}:~/${REMOTE_DIR}/"

echo "==> Setting up systemd user units"
ssh "${REMOTE}" bash -s <<'SETUP'
set -euo pipefail

REMOTE_DIR="devel/garage-door-monitor"
SYSTEMD_USER_DIR="${HOME}/.config/systemd/user"

mkdir -p "${SYSTEMD_USER_DIR}"

ln -sf "${HOME}/${REMOTE_DIR}/systemd/garage-door-monitor.service" "${SYSTEMD_USER_DIR}/garage-door-monitor.service"
ln -sf "${HOME}/${REMOTE_DIR}/systemd/garage-door-monitor.timer" "${SYSTEMD_USER_DIR}/garage-door-monitor.timer"

systemctl --user daemon-reload
systemctl --user enable --now garage-door-monitor.timer

echo ""
echo "==> Timer status:"
systemctl --user status garage-door-monitor.timer --no-pager || true

echo ""
echo "==> Recent logs:"
journalctl --user -u garage-door-monitor.service --no-pager -n 5 || true
SETUP

echo ""
echo "==> Deploy complete!"
```

- [ ] **Step 2: Make it executable**

```bash
chmod +x deploy.sh
```

- [ ] **Step 3: Commit**

```bash
git add deploy.sh
git commit -m "feat: deployment script for ilia@10.0.0.118"
```

---

### Task 6: Final Verification

- [ ] **Step 1: Run full test suite**

```bash
cd /Users/ilia/Devel/garage-door-monitor
bundle exec rake test
```

Expected: 7 tests, 7 assertions, 0 failures, 0 errors.

- [ ] **Step 2: Test CLI locally (with door in closed state)**

```bash
RATGDO_IP=10.0.0.166 NTFY_TOPIC=test-topic ruby bin/check_garage_door.rb
```

Expected: prints "Door OK" and exits 0 (assuming your door is currently closed).

- [ ] **Step 3: Commit any final changes**

```bash
git add -A
git commit -m "chore: final cleanup"
```

- [ ] **Step 4: Deploy**

```bash
./deploy.sh
```

Expected: files synced, systemd timer enabled, status output shows timer active.
