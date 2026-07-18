#!/bin/bash
set -euo pipefail

PLUTO_HOST="${PLUTO_HOST:-192.168.2.1}"
PLUTO_USER="${PLUTO_USER:-root}"
CRED_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/pluto-cb-scanner/deploy.env"
SSH_OPTIONS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null)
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

echo "[cb-scanner] stopping service"
ssh_cmd "[ -x /etc/init.d/S82lighttpd-cb-scanner ] && /etc/init.d/S82lighttpd-cb-scanner stop || true"
[ "$STOP_ONLY" -eq 1 ] && exit 0

echo "[cb-scanner] removing owned resources"
ssh_cmd "rm -rf /www-cb-scanner"
ssh_cmd "rm -f /etc/lighttpd-cb-scanner.conf /etc/init.d/S82lighttpd-cb-scanner /var/run/lighttpd-cb-scanner.pid /var/log/lighttpd-cb-scanner-error.log /var/log/lighttpd-cb-scanner-breakage.log"
echo "[cb-scanner] removed"
