#!/bin/bash
# Verify the persistent Pluto CB Scanner layout and optionally exercise the
# boot autorun path without rebooting the board.

set -euo pipefail

PATH="/ucrt64/bin:/usr/bin:/bin:$PATH"
export PATH

PLUTO_HOST="${PLUTO_HOST:-192.168.2.1}"
PLUTO_USER="${PLUTO_USER:-root}"
PORT="${PORT:-8050}"
API_PORT="${API_PORT:-8081}"
CRED_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/pluto-cb-scanner/deploy.env"
SSH_OPTIONS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null)
RESTART_TEST=0

case "${1:-}" in
  "") ;;
  --restart-test) RESTART_TEST=1 ;;
  *) echo "Usage: $0 [--restart-test]" >&2; exit 2 ;;
esac
[ "$#" -le 1 ] || { echo "Usage: $0 [--restart-test]" >&2; exit 2; }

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

if [ "$RESTART_TEST" -eq 1 ]; then
  echo "[cb-scanner-verify] exercising transient-state recreation and autorun"
  ssh_cmd "/mnt/jffs2/pluto_cb_scanner/cb-scanner-service stop; rm -rf /tmp/pluto_cb_scanner; /bin/sh /mnt/jffs2/autorun.sh; sleep 2"
fi

ssh_cmd "
  set -e
  test -s /mnt/jffs2/pluto_cb_scanner/www/index.html
  test -s /mnt/jffs2/pluto_cb_scanner/www/app.css
  test -s /mnt/jffs2/pluto_cb_scanner/www/app.js
  test -s /mnt/jffs2/pluto_cb_scanner/lighttpd-cb-scanner.conf
  test -x /mnt/jffs2/pluto_cb_scanner/cb-scanner-service
  test -x /mnt/jffs2/pluto_cb_scanner/uninstall.sh
  test -x /mnt/jffs2/autorun.sh
  grep -q PLUTO_AUTORUN_DISPATCHER_V1 /mnt/jffs2/autorun.sh
  test -x /mnt/jffs2/autorun.d/82-cb-scanner.sh
  if [ -f /mnt/jffs2/autorun.sh.before-pluto-cb-scanner ]; then
    test -x /mnt/jffs2/autorun.d/50-preexisting-autorun.sh
  fi
  test -s /media/pluto_cb_scanner/install/install-from-sd.sh
  test -s /media/pluto_cb_scanner/install/payload/www/app.js
  test -s /tmp/pluto_cb_scanner/lighttpd-cb-scanner.pid
  kill -0 \$(cat /tmp/pluto_cb_scanner/lighttpd-cb-scanner.pid)
  test ! -e /www-cb-scanner
  test ! -e /etc/lighttpd-cb-scanner.conf
  test ! -e /etc/init.d/S82lighttpd-cb-scanner
  wget -q -O - http://127.0.0.1:$PORT/ | grep -q 'CB-40 Scanner'
  wget -q -O - http://127.0.0.1:$PORT/system/health | grep -q '\"ok\"'
  wget -q -O - http://127.0.0.1:$API_PORT/system/health | grep -q '\"ok\"'
"

echo "[cb-scanner-verify] PASS: persistent code, transient runtime, SD installer, autorun, and HTTP health"
