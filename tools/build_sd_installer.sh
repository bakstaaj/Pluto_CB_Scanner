#!/bin/bash
# Build a self-contained Pluto CB Scanner installer folder for the SD card.

set -euo pipefail

PATH="/ucrt64/bin:/usr/bin:/bin:$PATH"
export PATH

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PORT="${PORT:-8050}"
API_PORT="${API_PORT:-8081}"
OUT_DIR="$PROJECT_DIR/dist/PlutoCBScannerInstall"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --output)
      [ "$#" -ge 2 ] || { echo "ERROR: --output requires a directory" >&2; exit 2; }
      OUT_DIR="$2"
      shift 2
      ;;
    *) echo "Usage: $0 [--output DIRECTORY]" >&2; exit 2 ;;
  esac
done

fail() { echo "[cb-scanner-package] ERROR: $*" >&2; exit 1; }
need_file() { [ -s "$1" ] || fail "missing source file: $1"; }

case "$PORT:$API_PORT" in
  *[!0-9:]*|:*|*:) fail "PORT and API_PORT must be numeric" ;;
esac
[ "$PORT" -ge 1 ] && [ "$PORT" -le 65535 ] || fail "PORT must be 1..65535"
[ "$API_PORT" -ge 1 ] && [ "$API_PORT" -le 65535 ] || fail "API_PORT must be 1..65535"
[ "$PORT" -ne "$API_PORT" ] || fail "PORT and API_PORT must be different"

case "$OUT_DIR" in
  "$PROJECT_DIR"/*) ;;
  *) fail "output must remain inside the project directory: $OUT_DIR" ;;
esac
[ "$OUT_DIR" != "$PROJECT_DIR" ] || fail "output cannot be the project root"

for file in \
  "$PROJECT_DIR/www/index.html" \
  "$PROJECT_DIR/www/app.css" \
  "$PROJECT_DIR/www/app.js" \
  "$PROJECT_DIR/deploy/lighttpd-cb-scanner.conf.in" \
  "$PROJECT_DIR/deploy/S82lighttpd-cb-scanner" \
  "$PROJECT_DIR/deploy/autorun-dispatcher.sh" \
  "$PROJECT_DIR/deploy/82-cb-scanner-autorun.sh" \
  "$PROJECT_DIR/deploy/install-from-sd.sh" \
  "$PROJECT_DIR/deploy/uninstall-on-pluto.sh"; do
  need_file "$file"
done

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/payload/www"

cp "$PROJECT_DIR/www/index.html" "$OUT_DIR/payload/www/index.html"
cp "$PROJECT_DIR/www/app.css" "$OUT_DIR/payload/www/app.css"
cp "$PROJECT_DIR/www/app.js" "$OUT_DIR/payload/www/app.js"
cp "$PROJECT_DIR/deploy/S82lighttpd-cb-scanner" "$OUT_DIR/payload/cb-scanner-service"
cp "$PROJECT_DIR/deploy/autorun-dispatcher.sh" "$OUT_DIR/payload/autorun-dispatcher.sh"
cp "$PROJECT_DIR/deploy/82-cb-scanner-autorun.sh" "$OUT_DIR/payload/82-cb-scanner-autorun.sh"
cp "$PROJECT_DIR/deploy/uninstall-on-pluto.sh" "$OUT_DIR/payload/uninstall-on-pluto.sh"
cp "$PROJECT_DIR/deploy/install-from-sd.sh" "$OUT_DIR/install-from-sd.sh"

sed -e "s/@PORT@/$PORT/g" -e "s/@API_PORT@/$API_PORT/g" \
  "$PROJECT_DIR/deploy/lighttpd-cb-scanner.conf.in" \
  > "$OUT_DIR/payload/lighttpd-cb-scanner.conf"

cat > "$OUT_DIR/payload/install.env" <<EOF
CB_SCANNER_PORT=$PORT
PLUTO_RADIO_API_PORT=$API_PORT
PERSISTENT_ROOT=/mnt/jffs2/pluto_cb_scanner
RUNTIME_ROOT=/tmp/pluto_cb_scanner
SD_INSTALL_ROOT=/media/pluto_cb_scanner/install
EOF

cat > "$OUT_DIR/README_INSTALL_ON_PLUTO.txt" <<EOF
Pluto CB Scanner persistent SD installer

Storage layout:
  /mnt/jffs2/pluto_cb_scanner  persistent application code and configuration
  /tmp/pluto_cb_scanner        transient PID, logs, and runtime state
  /media/pluto_cb_scanner      this installer and future large read-only data

Install or repair from the Pluto SSH shell:
  cd /media/pluto_cb_scanner/install
  chmod 755 install-from-sd.sh
  ./install-from-sd.sh --start

Open:
  http://192.168.2.1:$PORT/

The installer preserves an existing /mnt/jffs2/autorun.sh as a separate
autorun.d fragment before installing the shared dispatcher.
EOF

chmod 755 "$OUT_DIR/install-from-sd.sh" \
  "$OUT_DIR/payload/cb-scanner-service" \
  "$OUT_DIR/payload/autorun-dispatcher.sh" \
  "$OUT_DIR/payload/82-cb-scanner-autorun.sh" \
  "$OUT_DIR/payload/uninstall-on-pluto.sh"
chmod 644 "$OUT_DIR/README_INSTALL_ON_PLUTO.txt" "$OUT_DIR/payload/install.env" \
  "$OUT_DIR/payload/lighttpd-cb-scanner.conf" "$OUT_DIR/payload/www/"*

echo "[cb-scanner-package] installer ready: $OUT_DIR"
