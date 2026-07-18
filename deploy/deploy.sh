#!/bin/bash
set -euo pipefail

PLUTO_HOST="${PLUTO_HOST:-192.168.2.1}"
PLUTO_USER="${PLUTO_USER:-root}"
PORT="${PORT:-8050}"
API_PORT="${API_PORT:-8081}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
WEB_DIR="$PROJECT_DIR/www"
REMOTE_DOCROOT=/www-cb-scanner
REMOTE_CONF=/etc/lighttpd-cb-scanner.conf
REMOTE_INIT=/etc/init.d/S82lighttpd-cb-scanner
CRED_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/pluto-cb-scanner/deploy.env"
SSH_OPTIONS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null)

CHECK_ONLY=0
NO_START=0
for arg in "$@"; do
  case "$arg" in
    --check-only) CHECK_ONLY=1 ;;
    --no-start) NO_START=1 ;;
    *) echo "Unknown argument: $arg" >&2; exit 2 ;;
  esac
done

if [ -z "${PLUTO_PASS:-}" ] && [ -f "$CRED_FILE" ]; then
  # shellcheck disable=SC1090
  source "$CRED_FILE"
fi

log() { printf '[cb-scanner] %s\n' "$*"; }
fail() { printf '[cb-scanner] ERROR: %s\n' "$*" >&2; exit 1; }

ssh_cmd() {
  if [ -n "${PLUTO_PASS:-}" ] && command -v sshpass >/dev/null 2>&1; then
    sshpass -p "$PLUTO_PASS" ssh "${SSH_OPTIONS[@]}" "$PLUTO_USER@$PLUTO_HOST" "$@"
  else
    ssh "${SSH_OPTIONS[@]}" "$PLUTO_USER@$PLUTO_HOST" "$@"
  fi
}

scp_cmd() {
  if [ -n "${PLUTO_PASS:-}" ] && command -v sshpass >/dev/null 2>&1; then
    sshpass -p "$PLUTO_PASS" scp -O "${SSH_OPTIONS[@]}" "$@"
  else
    scp -O "${SSH_OPTIONS[@]}" "$@"
  fi
}

case "$PORT:$API_PORT" in
  *[!0-9:]*|:*|*:) fail "PORT and API_PORT must be numeric" ;;
esac
[ "$PORT" -ge 1 ] && [ "$PORT" -le 65535 ] || fail "PORT must be 1..65535"
[ "$API_PORT" -ge 1 ] && [ "$API_PORT" -le 65535 ] || fail "API_PORT must be 1..65535"
[ "$PORT" -ne "$API_PORT" ] || fail "PORT and API_PORT must be different"

for file in index.html app.css app.js; do
  [ -s "$WEB_DIR/$file" ] || fail "missing web asset: $WEB_DIR/$file"
done
for file in "$SCRIPT_DIR/lighttpd-cb-scanner.conf.in" "$SCRIPT_DIR/S82lighttpd-cb-scanner"; do
  [ -s "$file" ] || fail "missing deploy asset: $file"
done

log "checking SSH access to $PLUTO_USER@$PLUTO_HOST"
ssh_cmd true || fail "cannot reach Pluto over SSH"
ssh_cmd "command -v lighttpd >/dev/null 2>&1" || fail "lighttpd is not installed"
ssh_cmd "wget -q -O - http://127.0.0.1:$API_PORT/system/health | grep -q '\"ok\"'" || fail "resident radio API is not healthy on port $API_PORT"

LISTENERS="$(ssh_cmd "netstat -tln 2>/dev/null || true")"
if printf '%s\n' "$LISTENERS" | grep -q ":$PORT "; then
  EXISTING=0
  ssh_cmd "[ -s /var/run/lighttpd-cb-scanner.pid ] && kill -0 \$(cat /var/run/lighttpd-cb-scanner.pid) 2>/dev/null" && EXISTING=1 || true
  [ "$EXISTING" -eq 1 ] || fail "port $PORT is owned by another service"
fi

if [ "$CHECK_ONLY" -eq 1 ]; then
  log "preflight passed; no remote files changed"
  exit 0
fi

STAGE_DIR="$(mktemp -d "$PROJECT_DIR/.deploy-stage.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT
sed -e "s/@PORT@/$PORT/g" -e "s/@API_PORT@/$API_PORT/g" \
  "$SCRIPT_DIR/lighttpd-cb-scanner.conf.in" > "$STAGE_DIR/lighttpd-cb-scanner.conf"

log "stopping the prior CB scanner instance"
ssh_cmd "[ -x $REMOTE_INIT ] && $REMOTE_INIT stop || true"
ssh_cmd "mkdir -p $REMOTE_DOCROOT"

log "uploading web assets and service files"
scp_cmd "$WEB_DIR/index.html" "$WEB_DIR/app.css" "$WEB_DIR/app.js" "$PLUTO_USER@$PLUTO_HOST:$REMOTE_DOCROOT/"
scp_cmd "$STAGE_DIR/lighttpd-cb-scanner.conf" "$PLUTO_USER@$PLUTO_HOST:$REMOTE_CONF"
scp_cmd "$SCRIPT_DIR/S82lighttpd-cb-scanner" "$PLUTO_USER@$PLUTO_HOST:$REMOTE_INIT"
ssh_cmd "chmod 755 $REMOTE_INIT && lighttpd -tt -f $REMOTE_CONF"

if [ "$NO_START" -eq 1 ]; then
  log "installed without starting; run $REMOTE_INIT start on the Pluto"
  exit 0
fi

ssh_cmd "$REMOTE_INIT start"
sleep 1
ssh_cmd "wget -q -O - http://127.0.0.1:$PORT/ | grep -q 'CB-40 Scanner'" || fail "web health check failed"
ssh_cmd "wget -q -O - http://127.0.0.1:$PORT/system/health | grep -q '\"ok\"'" || fail "API proxy health check failed"
log "ready at http://$PLUTO_HOST:$PORT/"
