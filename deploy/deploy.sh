#!/bin/bash
set -euo pipefail

PATH="/ucrt64/bin:/usr/bin:/bin:$PATH"
export PATH

PLUTO_HOST="${PLUTO_HOST:-192.168.2.1}"
PLUTO_USER="${PLUTO_USER:-root}"
PORT="${PORT:-8050}"
API_PORT="${API_PORT:-8081}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_INSTALLER="$PROJECT_DIR/tools/build_sd_installer.sh"
REMOTE_APP_ROOT=/mnt/jffs2/pluto_cb_scanner
REMOTE_RUNTIME_ROOT=/tmp/pluto_cb_scanner
REMOTE_SD_ROOT=/media/pluto_cb_scanner
REMOTE_INSTALLER=$REMOTE_SD_ROOT/install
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

for file in \
  "$PROJECT_DIR/www/index.html" \
  "$PROJECT_DIR/www/app.css" \
  "$PROJECT_DIR/www/app.js" \
  "$SCRIPT_DIR/lighttpd-cb-scanner.conf.in" \
  "$SCRIPT_DIR/S82lighttpd-cb-scanner" \
  "$SCRIPT_DIR/autorun-dispatcher.sh" \
  "$SCRIPT_DIR/82-cb-scanner-autorun.sh" \
  "$SCRIPT_DIR/install-from-sd.sh" \
  "$SCRIPT_DIR/uninstall-on-pluto.sh" \
  "$BUILD_INSTALLER"; do
  [ -s "$file" ] || fail "missing deploy asset: $file"
done

log "checking SSH access to $PLUTO_USER@$PLUTO_HOST"
ssh_cmd true || fail "cannot reach Pluto over SSH"
ssh_cmd "command -v lighttpd >/dev/null 2>&1" || fail "lighttpd is not installed"
ssh_cmd "wget -q -O - http://127.0.0.1:$API_PORT/system/health | grep -q '\"ok\"'" || \
  fail "resident radio API is not healthy on port $API_PORT"
ssh_cmd "test -d /mnt/jffs2 && test -w /mnt/jffs2" || fail "/mnt/jffs2 is unavailable or not writable"
ssh_cmd "grep -qs ' /media ' /proc/mounts && test -w /media" || \
  fail "the SD data partition is not mounted read-write at /media"

LISTENERS="$(ssh_cmd "netstat -tln 2>/dev/null || true")"
if printf '%s\n' "$LISTENERS" | grep -q ":$PORT "; then
  EXISTING=0
  ssh_cmd "[ -s $REMOTE_RUNTIME_ROOT/lighttpd-cb-scanner.pid ] && kill -0 \$(cat $REMOTE_RUNTIME_ROOT/lighttpd-cb-scanner.pid) 2>/dev/null" && EXISTING=1 || true
  ssh_cmd "[ -s /var/run/lighttpd-cb-scanner.pid ] && kill -0 \$(cat /var/run/lighttpd-cb-scanner.pid) 2>/dev/null" && EXISTING=1 || true
  [ "$EXISTING" -eq 1 ] || fail "port $PORT is owned by another service"
fi

if [ "$CHECK_ONLY" -eq 1 ]; then
  log "persistent-deploy preflight passed; no remote files changed"
  exit 0
fi

STAGE_DIR="$(mktemp -d "$PROJECT_DIR/.deploy-stage.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT
INSTALLER_DIR="$STAGE_DIR/PlutoCBScannerInstall"
PORT="$PORT" API_PORT="$API_PORT" "$BUILD_INSTALLER" --output "$INSTALLER_DIR"

log "uploading self-contained installer to persistent SD storage"
ssh_cmd "mkdir -p $REMOTE_SD_ROOT && rm -rf $REMOTE_INSTALLER.new"
scp_cmd -r "$INSTALLER_DIR" "$PLUTO_USER@$PLUTO_HOST:$REMOTE_INSTALLER.new"
ssh_cmd "rm -rf $REMOTE_INSTALLER.previous; [ ! -d $REMOTE_INSTALLER ] || mv $REMOTE_INSTALLER $REMOTE_INSTALLER.previous; mv $REMOTE_INSTALLER.new $REMOTE_INSTALLER; rm -rf $REMOTE_INSTALLER.previous"

INSTALL_ARG=--start
[ "$NO_START" -eq 1 ] && INSTALL_ARG=--no-start
log "installing runtime code under /mnt/jffs2"
ssh_cmd "chmod 755 $REMOTE_INSTALLER/install-from-sd.sh && $REMOTE_INSTALLER/install-from-sd.sh $INSTALL_ARG"

if [ "$NO_START" -eq 1 ]; then
  log "installed persistently without starting; run $REMOTE_APP_ROOT/cb-scanner-service start on the Pluto"
  exit 0
fi

sleep 1
ssh_cmd "wget -q -O - http://127.0.0.1:$PORT/ | grep -q 'CB-40 Scanner'" || fail "web health check failed"
ssh_cmd "wget -q -O - http://127.0.0.1:$PORT/system/health | grep -q '\"ok\"'" || fail "API proxy health check failed"
ssh_cmd "test -s $REMOTE_RUNTIME_ROOT/lighttpd-cb-scanner.pid && kill -0 \$(cat $REMOTE_RUNTIME_ROOT/lighttpd-cb-scanner.pid)" || fail "persistent service is not running"
log "persistent installation ready at http://$PLUTO_HOST:$PORT/"
log "code=$REMOTE_APP_ROOT runtime=$REMOTE_RUNTIME_ROOT installer=$REMOTE_INSTALLER"
