#!/bin/bash
set -euo pipefail

PATH="/ucrt64/bin:/usr/bin:/bin:$PATH"
export PATH

PLUTO_HOST="${PLUTO_HOST:-192.168.2.1}"
PLUTO_USER="${PLUTO_USER:-root}"
CRED_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/pluto-cb-scanner/deploy.env"
SSH_OPTIONS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null)
APP_ROOT=/mnt/jffs2/pluto_cb_scanner
STOP_ONLY=0

case "${1:-}" in
  "") ;;
  --stop-only) STOP_ONLY=1 ;;
  *) echo "Usage: $0 [--stop-only]" >&2; exit 2 ;;
esac
[ "$#" -le 1 ] || { echo "Usage: $0 [--stop-only]" >&2; exit 2; }

if [ -z "${PLUTO_PASS:-}" ] && [ -f "$CRED_FILE" ]; then
  # shellcheck disable=SC1090
  source "$CRED_FILE"
fi

ssh_cmd() {
  if [ -n "${PLUTO_PASS:-}" ] && command -v sshpass >/dev/null 2>&1; then
    sshpass -p "$PLUTO_PASS" ssh "${SSH_OPTIONS[@]}" "$PLUTO_USER@$PLUTO_HOST" "$@"
  else
    ssh "${SSH_OPTIONS[@]}" "$PLUTO_USER@$PLUTO_HOST" "$@"
  fi
}

echo "[cb-scanner] stopping persistent service"
ssh_cmd "[ -x $APP_ROOT/cb-scanner-service ] && $APP_ROOT/cb-scanner-service stop || true"
[ "$STOP_ONLY" -eq 1 ] && exit 0

echo "[cb-scanner] removing persistent code, transient state, and SD installer"
ssh_cmd "[ -x $APP_ROOT/uninstall.sh ] && $APP_ROOT/uninstall.sh --remove-sd" || {
  echo "[cb-scanner] ERROR: persistent uninstall helper is unavailable" >&2
  exit 1
}
echo "[cb-scanner] removed"
