#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(git rev-parse --show-toplevel)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/etc" "$tmp/state" "$tmp/units"
touch "$tmp/units/hysteria2-hop.service"
cat > "$tmp/etc/monitor.env" <<'EOF'
TELEGRAM_BOT_TOKEN=123456:abcdefghijklmnopqrstuvwxyzABCDE
TELEGRAM_CHAT_ID=123456789
RESTART_INTERVAL_HOURS=24
EOF
chmod 600 "$tmp/etc/monitor.env"
cat > "$tmp/bin/systemctl" <<'MOCK'
#!/usr/bin/env bash
case "$*" in
  *list-unit-files*) echo 'hysteria2-hop.service enabled' ;;
  *cat*) echo 'ExecStart=/usr/local/bin/hysteria server -c /etc/hysteria2-hop/config.yaml' ;;
  *is-active*) [[ "${MOCK_ACTIVE:-inactive}" == active ]] ;;
  *restart*) echo "$2" >> "$MOCK_RESTARTS" ;;
  *) exit 0 ;;
esac
MOCK
cat > "$tmp/bin/journalctl" <<'MOCK'
#!/usr/bin/env bash
printf '%s\\n' "$*" >> "$MOCK_JOURNAL_ARGS"
printf '%s\\n' "${MOCK_LOGS:-}"
MOCK
cat > "$tmp/bin/curl" <<'MOCK'
#!/usr/bin/env bash
echo sent >> "$MOCK_NOTIFICATIONS"
printf '{"ok":true}\n'
MOCK
chmod +x "$tmp/bin/"*
printf 'listen: ":12345-23456"\n' > "$tmp/etc/config.yaml"
export PATH="$tmp/bin:$PATH"
export MOCK_RESTARTS="$tmp/restarts" MOCK_NOTIFICATIONS="$tmp/notifications" MOCK_JOURNAL_ARGS="$tmp/journal-args"
export HY2_TEST_BASE="$tmp/etc" HY2_TEST_STATE_DIR="$tmp/state" HY2_TEST_LOCK_FILE="$tmp/lock" HY2_TEST_UNIT_DIR="$tmp/units"
export TELEGRAM_BOT_TOKEN=unused TELEGRAM_CHAT_ID=unused
helper="$ROOT/hy2-watchdog.sh"
bash -n "$helper"

# First failed health check sends one alert; repeated checks are deduplicated.
MOCK_ACTIVE=inactive bash "$helper" health
[[ "$(cat "$tmp/state/hysteria2-hop.state")" == fault ]]
MOCK_ACTIVE=inactive bash "$helper" health
[[ "$(wc -l < "$MOCK_NOTIFICATIONS")" -eq 1 ]]

# Recovery sends one recovery notification.
MOCK_ACTIVE=active bash "$helper" health
[[ "$(cat "$tmp/state/hysteria2-hop.state")" == ok ]]
[[ "$(wc -l < "$MOCK_NOTIFICATIONS")" -eq 2 ]]

# ACME HTTP 429 is not a node-down fault when the service itself is healthy.
MOCK_ACTIVE=active MOCK_LOGS='authorization failed: HTTP 429 rateLimited' bash "$helper" health
[[ "$(wc -l < "$MOCK_NOTIFICATIONS")" -eq 2 ]]

# Recent ACME HTTP 429 suppresses scheduled restart (bounded to the last 2 hours).
MOCK_LOGS='authorization failed: HTTP 429 rateLimited' bash "$helper" restart
[[ ! -s "$MOCK_RESTARTS" ]]
grep -Fq -- '--since 2 hours ago' "$MOCK_JOURNAL_ARGS"

# Healthy node is restarted by the scheduled worker.
MOCK_LOGS='' bash "$helper" restart
[[ "$(cat "$MOCK_RESTARTS")" == hysteria2-hop ]]
echo 'PASS: watchdog alert deduplication, recovery, ACME rate-limit guard, scheduled restart'