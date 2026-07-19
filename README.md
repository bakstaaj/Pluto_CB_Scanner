# Pluto CB-40 Scanner

Browser-based 40-channel AM CB scanner for the Pluto radio appliance firmware.
The browser controls the resident `pluto-radio-api`; RF tuning, AM demodulation,
squelch, and live WAV generation remain firmware responsibilities.

## Hardware

- ADALM-Pluto running the Bakstaaj firmware with `pluto-radio-api`
- Ham It Up (or compatible) +125 MHz upconverter
- CB antenna and suitable filtering

RF path: `CB antenna -> powered +125 MHz upconverter -> Pluto RX1`. A CB antenna
connected directly to RX1 cannot work with this profile because the Pluto LO is
in the 152 MHz translated band, not the original 27 MHz CB band.

The scanner displays the real CB frequency and sends the translated Pluto LO
frequency (`CB frequency + 125 MHz`) to the `CB_AM_HAMITUP` firmware profile.
Receive only: this application never calls a transmit endpoint.

Control and status requests use the isolated port 8050 reverse proxy. Live WAV
audio is read directly from the firmware dashboard origin on port 80 because
the Pluto's older secondary lighttpd proxy buffers unbounded media responses.

The reusable development, MSYS2, Docker, testing, deployment, and safety
workflow is documented in [DEVELOPMENT_DEPLOYMENT_PLAYBOOK.md](DEVELOPMENT_DEPLOYMENT_PLAYBOOK.md).

## Quick start

From MSYS2/Git Bash:

```sh
cd pluto_cb_scanner
make test
./deploy/deploy.sh --check-only
./deploy/deploy.sh
```

Deployment is persistent. The host builds a self-contained installer, stores it
on the SD data partition, installs the runtime under JFFS2, registers a boot
fragment without replacing an existing application autorun, and starts the
scanner. The SD data partition must be mounted read-write at `/media`.

Open `http://192.168.2.1:8050/`, choose a squelch threshold, and press
**Full Scan**. Click any numbered channel to hold it. **Stop receiver** calls
the firmware `/radio/stop` endpoint and releases the radio.

Every **Full Scan** and numbered-channel click starts or retunes the backend and
then enables receiver audio as part of that same user action. If a browser
blocks the first attempt, the scan pauses while leaving the backend and stream
URL ready; click **Full Scan** or the desired channel once more. Firmware level
and squelch telemetry is generated only while the WAV reader consumes the FIFO.

The Pluto address, SSH user, web port, and radio API port can be overridden:

```sh
PLUTO_HOST=192.168.3.1 PORT=8051 ./deploy/deploy.sh
```

Run `./deploy/setup-pluto-auth.sh` once to install an SSH key or store a local
project-scoped password for `sshpass`.

## Local development

```sh
make serve
```

Then open `http://127.0.0.1:8050`. The UI loads locally, but radio operations
still require a reachable API. For a deployed scanner, leave the API base blank
so requests use the same-origin reverse proxy.

## Persistent storage layout

The deployment follows the Pluto application storage policy:

- `/mnt/jffs2/pluto_cb_scanner` — persistent web files, lighttpd configuration,
  service wrapper, install metadata, and uninstall helper.
- `/tmp/pluto_cb_scanner` — non-persistent PID, logs, and runtime state. This is
  recreated at every boot.
- `/media/pluto_cb_scanner/install` — self-contained SD-card installer and its
  payload. Future large read-only application data belongs under
  `/media/pluto_cb_scanner`, not in JFFS2.
- `/mnt/jffs2/autorun.d/82-cb-scanner.sh` — scanner boot fragment.

The firmware sources only `/mnt/jffs2/autorun.sh`. On first persistent install,
the scanner preserves an existing autorun as
`/mnt/jffs2/autorun.d/50-preexisting-autorun.sh` and installs a small dispatcher.
Each fragment runs in its own subshell, so an `exit` or failure in one app does
not suppress the others.

Reinstall or repair directly from the SD card on the Pluto:

```sh
cd /media/pluto_cb_scanner/install
chmod 755 install-from-sd.sh
./install-from-sd.sh --start
```

Build the installer locally without deploying it:

```sh
./tools/build_sd_installer.sh
```

Verify the installed layout and exercise the autorun path without rebooting:

```sh
./tools/verify_persistent_deploy.sh --restart-test
```

It does not modify port 80, `/www`, the firmware lighttpd configuration, or the
resident API on port 8081. Stop it without removing persistent files using
`./deploy/undeploy.sh --stop-only`. Remove its JFFS2 runtime, transient data, SD
installer, and boot fragment using `./deploy/undeploy.sh`.

## Scanner behavior

- Standard FCC 40-channel frequency plan, including the non-monotonic channel
  23/24/25 assignments.
- Retunes an existing AM audio session in place for fast channel changes.
- Runs firmware squelch at its -100 dBFS floor and applies the selected scanner
  threshold immediately from `audio.rms_level`. The browser mutes and unmutes
  receiver audio locally, so changing squelch does not restart the IIO backend.
- Uses the firmware profile's 8x decoded-AM baseline by default. The application
  omits `output_gain` at that setting and only sends an override for operator
  boosts from 8x through 16x.
- Applies RX gain changes in place during an active scan. Squelch changes take
  effect immediately in the browser without a backend restart. Decoded audio
  gain changes are debounced and restart the audio backend on the active channel
  because that control is fixed when the firmware DSP process starts.
  The app stops the old backend before detaching its WAV reader, preventing a
  broken-pipe stream failure during that replacement.
  Hold and candidate-check changes are consumed directly by the running scan loop.
- Surveys all 40 channels in one 480 kHz, 512-bin firmware spectrum snapshot
  and tunes directly to the strongest channel. If that candidate does not open
  squelch, the app immediately surveys the full band again instead of stepping
  linearly. The app briefly releases the audio IIO stream before each survey
  because the firmware spectrum and audio backends share the Pluto RX device.
- Holds an active channel until the configured silence interval expires.
- Persists UI settings in browser local storage.
- Defaults to live RX. Synthetic audio mode uses the firmware
  `simulated_pcm` backend, requires no antenna or cable, and holds one channel.
  The current simulator does not publish RMS or squelch telemetry, so it tests
  browser audio delivery but cannot test scanner channel detection.
  Changing the simulation checkbox stops the current receiver and clears the
  browser audio buffer before another mode can start.

## Safety and coexistence

The radio API owns one shared Pluto RF chain. Starting this scanner can retune
or replace a session started by another application. Stop other radio clients
first, and use **Stop receiver** when finished. The scanner never enables TX.

## Cabled loopback diagnostic

The simulation checkbox is not the cabled loopback test. With a correctly
attenuated TX-to-RX cable installed, run the bounded diagnostic separately:

```sh
CONFIRM_LIVE_TX=YES ./tools/run_cb_loopback_test.sh
```

This deliberately guarded tool calls `/radio/loopback/demod`, transmits a short
AM test tone at the channel 19 translated frequency, and returns firmware
metrics. It temporarily owns the complete RF chain, so stop the scanner first.
The firmware backend's `passed` field uses a sensitive tone-SNR test and can
detect direct on-board TX/RX leakage with the cable removed. Treat the result as
a DSP-path check, not proof of cable continuity; compare connected and
disconnected `tone_dbfs`, `rx_rms_dbfs`, and `tone_snr_db` measurements when
validating the external cable path.
