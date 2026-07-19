#!/bin/bash
set -euo pipefail

PATH="/ucrt64/bin:/usr/bin:/bin:$PATH"
export PATH

BASE_URL="${BASE_URL:-http://192.168.2.1}"

if [ "${CONFIRM_LIVE_TX:-}" != "YES" ]; then
  printf '%s\n' \
    'Refusing live TX loopback without explicit confirmation.' \
    '' \
    'Required setup:' \
    '  - Pluto TX connected to Pluto RX through at least 30 dB attenuation' \
    '  - no antenna connected to the TX path' \
    '  - scanner and other radio clients stopped' \
    '' \
    'Run again with: CONFIRM_LIVE_TX=YES ./tools/run_cb_loopback_test.sh' >&2
  exit 2
fi

command -v curl >/dev/null 2>&1 || { echo "curl is required" >&2; exit 1; }

payload='{
  "rx_profile":"CB_AM_HAMITUP",
  "tx_profile":"TX_AUDIO_AM",
  "frequency_hz":152185000,
  "rx_if_offset_hz":0,
  "rx_gain_db":55,
  "tx_gain_db":-35,
  "tx_amplitude":0.05,
  "tx_audio_tone_hz":1000,
  "tx_am_modulation_index":0.8,
  "duration_seconds":5,
  "capture_seconds":4,
  "confirm_live_tx":true
}'

echo "Running bounded CB AM loopback diagnostic against $BASE_URL"
curl --fail-with-body --silent --show-error \
  -H 'Content-Type: application/json' \
  -d "$payload" \
  "$BASE_URL/radio/loopback/demod"
printf '\n'
