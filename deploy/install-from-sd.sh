#!/bin/sh
# Install the Pluto CB Scanner from its self-contained SD-card package.

set -eu

APP_ROOT=/mnt/jffs2/pluto_cb_scanner
RUNTIME_ROOT=/tmp/pluto_cb_scanner
AUTORUN=/mnt/jffs2/autorun.sh
AUTORUN_DIR=/mnt/jffs2/autorun.d
AUTORUN_FRAGMENT=$AUTORUN_DIR/82-cb-scanner.sh
AUTORUN_BACKUP=/mnt/jffs2/autorun.sh.before-pluto-cb-scanner
LEGACY_FRAGMENT=$AUTORUN_DIR/50-preexisting-autorun.sh
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
PAYLOAD=$SCRIPT_DIR/payload
START_APP=1

case "${1:-}" in
  ""|--start) ;;
  --no-start) START_APP=0 ;;
  *) echo "Usage: $0 [--start|--no-start]" >&2; exit 2 ;;
esac
[ "$#" -le 1 ] || { echo "Usage: $0 [--start|--no-start]" >&2; exit 2; }

fail() { echo "[cb-scanner-install] ERROR: $*" >&2; exit 1; }
need_file() { [ -s "$1" ] || fail "missing package file: $1"; }

need_file "$PAYLOAD/www/index.html"
need_file "$PAYLOAD/www/app.css"
need_file "$PAYLOAD/www/app.js"
need_file "$PAYLOAD/lighttpd-cb-scanner.conf"
need_file "$PAYLOAD/cb-scanner-service"
need_file "$PAYLOAD/autorun-dispatcher.sh"
need_file "$PAYLOAD/82-cb-scanner-autorun.sh"
need_file "$PAYLOAD/uninstall-on-pluto.sh"
need_file "$PAYLOAD/install.env"

mkdir -p /mnt/jffs2 "$AUTORUN_DIR" "$APP_ROOT" "$APP_ROOT/www" "$RUNTIME_ROOT"

# Stop either the persistent service or the former rootfs installation before
# replacing files.
[ -x "$APP_ROOT/cb-scanner-service" ] && "$APP_ROOT/cb-scanner-service" stop || true
[ -x /etc/init.d/S82lighttpd-cb-scanner ] && /etc/init.d/S82lighttpd-cb-scanner stop || true

cp "$PAYLOAD/www/index.html" "$APP_ROOT/www/index.html"
cp "$PAYLOAD/www/app.css" "$APP_ROOT/www/app.css"
cp "$PAYLOAD/www/app.js" "$APP_ROOT/www/app.js"
cp "$PAYLOAD/lighttpd-cb-scanner.conf" "$APP_ROOT/lighttpd-cb-scanner.conf"
cp "$PAYLOAD/cb-scanner-service" "$APP_ROOT/cb-scanner-service"
cp "$PAYLOAD/uninstall-on-pluto.sh" "$APP_ROOT/uninstall.sh"
cp "$PAYLOAD/install.env" "$APP_ROOT/install.env"
chmod 755 "$APP_ROOT/cb-scanner-service" "$APP_ROOT/uninstall.sh"
chmod 644 "$APP_ROOT/www/index.html" "$APP_ROOT/www/app.css" "$APP_ROOT/www/app.js" \
  "$APP_ROOT/lighttpd-cb-scanner.conf" "$APP_ROOT/install.env"

# Preserve the one pre-existing autorun as a separate fragment before
# installing the dispatcher. Each fragment is run in a subshell so an `exit`
# in one application cannot prevent another application from starting.
if [ -f "$AUTORUN" ] && ! grep -q 'PLUTO_AUTORUN_DISPATCHER_V1' "$AUTORUN"; then
  if [ ! -f "$AUTORUN_BACKUP" ]; then
    cp "$AUTORUN" "$AUTORUN_BACKUP"
    chmod 755 "$AUTORUN_BACKUP"
  fi
  cp "$AUTORUN" "$LEGACY_FRAGMENT"
  chmod 755 "$LEGACY_FRAGMENT"
fi

cp "$PAYLOAD/autorun-dispatcher.sh" "$AUTORUN"
cp "$PAYLOAD/82-cb-scanner-autorun.sh" "$AUTORUN_FRAGMENT"
chmod 755 "$AUTORUN" "$AUTORUN_FRAGMENT"

# Remove only the old non-persistent scanner installation after the persistent
# copy and autorun entry are safely in place.
rm -rf /www-cb-scanner
rm -f /etc/lighttpd-cb-scanner.conf /etc/init.d/S82lighttpd-cb-scanner \
  /var/run/lighttpd-cb-scanner.pid /var/log/lighttpd-cb-scanner-error.log \
  /var/log/lighttpd-cb-scanner-breakage.log

/usr/sbin/lighttpd -tt -f "$APP_ROOT/lighttpd-cb-scanner.conf" || fail "lighttpd configuration rejected"

if [ "$START_APP" -eq 1 ]; then
  "$APP_ROOT/cb-scanner-service" start || fail "service failed to start"
fi

sync
echo "[cb-scanner-install] persistent install complete"
echo "[cb-scanner-install] code:      $APP_ROOT"
echo "[cb-scanner-install] runtime:   $RUNTIME_ROOT"
echo "[cb-scanner-install] installer: $SCRIPT_DIR"
