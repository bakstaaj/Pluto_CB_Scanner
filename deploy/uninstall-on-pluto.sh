#!/bin/sh
# Remove the persistent Pluto CB Scanner and restore the pre-install autorun
# when no other autorun.d applications depend on the dispatcher.

set -eu

APP_ROOT=/mnt/jffs2/pluto_cb_scanner
RUNTIME_ROOT=/tmp/pluto_cb_scanner
SD_ROOT=/media/pluto_cb_scanner
AUTORUN=/mnt/jffs2/autorun.sh
AUTORUN_DIR=/mnt/jffs2/autorun.d
AUTORUN_FRAGMENT=$AUTORUN_DIR/82-cb-scanner.sh
AUTORUN_BACKUP=/mnt/jffs2/autorun.sh.before-pluto-cb-scanner
LEGACY_FRAGMENT=$AUTORUN_DIR/50-preexisting-autorun.sh
REMOVE_SD=0

case "${1:-}" in
  "") ;;
  --remove-sd) REMOVE_SD=1 ;;
  *) echo "Usage: $0 [--remove-sd]" >&2; exit 2 ;;
esac
[ "$#" -le 1 ] || { echo "Usage: $0 [--remove-sd]" >&2; exit 2; }

[ -x "$APP_ROOT/cb-scanner-service" ] && "$APP_ROOT/cb-scanner-service" stop || true
rm -f "$AUTORUN_FRAGMENT"

OTHER_FRAGMENT=""
if [ -d "$AUTORUN_DIR" ]; then
  for fragment in "$AUTORUN_DIR"/*.sh; do
    [ -f "$fragment" ] || continue
    [ "$fragment" = "$LEGACY_FRAGMENT" ] && continue
    OTHER_FRAGMENT=$fragment
    break
  done
fi

if [ -z "$OTHER_FRAGMENT" ] && [ -f "$AUTORUN" ] && \
  grep -q 'PLUTO_AUTORUN_DISPATCHER_V1' "$AUTORUN"; then
  if [ -f "$AUTORUN_BACKUP" ]; then
    cp "$AUTORUN_BACKUP" "$AUTORUN"
    chmod 755 "$AUTORUN"
  else
    rm -f "$AUTORUN"
  fi
  rm -f "$LEGACY_FRAGMENT" "$AUTORUN_BACKUP"
  rmdir "$AUTORUN_DIR" 2>/dev/null || true
fi

rm -rf "$APP_ROOT" "$RUNTIME_ROOT"
if [ "$REMOVE_SD" -eq 1 ]; then
  rm -rf "$SD_ROOT"
fi
sync
echo "[cb-scanner] persistent installation removed"
