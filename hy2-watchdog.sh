#!/usr/bin/env bash
set -Eeuo pipefail
BASE="${HY2_TEST_BASE:-/etc/hysteria2-hop}"
ENV_FILE=$BASE/monitor.env
STATE_DIR="${HY2_TEST_STATE_DIR:-/var/lib/hy2-watchdog}"
LOCK_FILE="${HY2_TEST_LOCK_FILE:-/run/lock/hy2-watchdog.lock}"
UNIT_DIR="${HY2_TEST_UNIT_DIR:-/etc/systemd/system}"
LOG_TAG=hy2-watchdog
[[ -r $ENV_FILE ]] || { logger -t "$LOG_TAG" 'monitor.env missing'; exit 1; }
set -a
. "$ENV_FILE"
set +a
mkdir -p "$STATE_DIR"
chmod 700 "$STATE_DIR"
exec 9>"$LOCK_FILE"
flock -n 9 || exit 0

notify_telegram() {
  local message="$1" response
  [[ -n ${TELEGRAM_BOT_TOKEN:-} && -n ${TELEGRAM_CHAT_ID:-} ]] || return 1
  response="$(curl -fsS --connect-timeout 8 --max-time 15 --config <(printf 'url = "https://api.telegram.org/bot%s/sendMessage"\n' "$TELEGRAM_BOT_TOKEN") --data-urlencode "chat_id=$TELEGRAM_CHAT_ID" --data-urlencode "text=$message" 2>/dev/null)" || return 1
  grep -q '"ok":true' <<< "$response"
}

managed_services() {
  local svc
  for svc in $(systemctl list-unit-files --type=service --no-legend 'hysteria2-hop*.service' 2>/dev/null | awk '{print $1}' | sed 's/\.service$//' | sort -u); do
    [[ -f $UNIT_DIR/$svc.service ]] || continue
    systemctl cat "$svc" 2>/dev/null | grep -Fq '/usr/local/bin/hysteria server -c /etc/hysteria2-hop/' || continue
    printf '%s\n' "$svc"
  done
}

config_for() {
  local svc="$1" key
  if [[ "$svc" == hysteria2-hop ]]; then printf '%s\n' "$BASE/config.yaml"; return; fi
  key="${svc#hysteria2-hop-n}"
  [[ "$key" != "$svc" ]] || return 1
  printf '%s\n' "$BASE/nodes/$key/config.yaml"
}

fault_for() {
  local svc="$1" cfg logs
  cfg="$(config_for "$svc")" || { printf '无法识别节点配置路径'; return; }
  [[ -s "$cfg" ]] || { printf '节点配置文件不存在或为空'; return; }
  systemctl is-active --quiet "$svc" || { printf 'systemd 服务未处于 active 状态'; return; }
  logs="$(journalctl -u "$svc" -n 30 --no-pager 2>/dev/null || true)"
  if grep -Eqi 'rateLimited|too many failed authorizations|HTTP 429' <<< "$logs"; then
    printf '检测到 ACME HTTP 429 限流；为避免继续触发限流，请检查证书状态'
    return
  fi
  return 0
}

health_check() {
  local svc fault state_file previous label message
  while IFS= read -r svc; do
    [[ -n "$svc" ]] || continue
    state_file="$STATE_DIR/$svc.state"
    label="$svc"
    if [[ "$svc" == hysteria2-hop-n* ]]; then
      label="$(cat "$(config_for "$svc" | xargs dirname)/id.txt" 2>/dev/null || printf '%s' "$svc")"
    fi
    fault="$(fault_for "$svc" || true)"
    previous="$(cat "$state_file" 2>/dev/null || printf 'ok')"
    if [[ -n "$fault" ]]; then
      if [[ "$previous" != fault ]]; then
        message="⚠️ Hysteria2 节点异常\n节点：$label\n服务：$svc\n原因：$fault\n时间：$(date -Is)"
        if notify_telegram "$message"; then printf 'fault\n' > "$state_file"; chmod 600 "$state_file"; logger -t "$LOG_TAG" "$svc fault notification sent";
        else logger -t "$LOG_TAG" "$svc fault detected; Telegram notification failed, will retry"; fi
      fi
    elif [[ "$previous" == fault ]]; then
      message="✅ Hysteria2 节点已恢复\n节点：$label\n服务：$svc\n时间：$(date -Is)"
      if notify_telegram "$message"; then printf 'ok\n' > "$state_file"; chmod 600 "$state_file"; logger -t "$LOG_TAG" "$svc recovery notification sent";
      else logger -t "$LOG_TAG" "$svc recovered; Telegram notification failed, will retry"; fi
    else
      printf 'ok\n' > "$state_file"; chmod 600 "$state_file"
    fi
  done < <(managed_services)
}

scheduled_restart() {
  local svc logs
  while IFS= read -r svc; do
    [[ -n "$svc" ]] || continue
    logs="$(journalctl -u "$svc" -n 100 --no-pager 2>/dev/null || true)"
    if grep -Eqi 'rateLimited|too many failed authorizations|HTTP 429' <<< "$logs"; then
      logger -t "$LOG_TAG" "$svc restart skipped: ACME HTTP 429/rate limit detected"
      notify_telegram "⏭️ 定时重启已跳过\n服务：$svc\n原因：检测到 ACME HTTP 429 限流，避免反复申请证书\n时间：$(date -Is)" || true
      continue
    fi
    if systemctl restart "$svc"; then
      logger -t "$LOG_TAG" "$svc scheduled restart completed"
    else
      logger -t "$LOG_TAG" "$svc scheduled restart failed"
      notify_telegram "❌ Hysteria2 定时重启失败\n服务：$svc\n时间：$(date -Is)" || true
    fi
  done < <(managed_services)
}

case "${1:-health}" in
  health) health_check ;;
  restart) scheduled_restart ;;
  *) echo 'usage: hy2-watchdog {health|restart}' >&2; exit 2 ;;
esac
