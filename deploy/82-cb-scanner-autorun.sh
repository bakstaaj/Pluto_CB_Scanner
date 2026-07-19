#!/bin/sh
# Persistent Pluto CB Scanner startup fragment.

APP_ROOT=/mnt/jffs2/pluto_cb_scanner
RUNTIME_ROOT=/tmp/pluto_cb_scanner
SERVICE=$APP_ROOT/cb-scanner-service

mkdir -p "$RUNTIME_ROOT"
if [ ! -x "$SERVICE" ]; then
  echo "CB scanner service is missing: $SERVICE" >> "$RUNTIME_ROOT/autorun.log"
  exit 0
fi

"$SERVICE" start >> "$RUNTIME_ROOT/autorun.log" 2>&1 || true
