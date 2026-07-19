# Pluto Web Application Development and Deployment Playbook

This document records the development, scripting, testing, and Pluto upload
process used for the Pluto CB-40 Scanner. It is intended to be copied and
adapted when building other browser applications for the same firmware.

The central design rule is simple:

> Let the resident firmware own the Pluto radio, DSP processes, telemetry, and
> live media. Let each application be a small client of that firmware API.

This arrangement avoids duplicating low-level IIO code in every application,
keeps RF safety policy in one place, and makes most UI work testable without
building or reflashing firmware.

## 1. Resulting application model

The scanner uses four layers:

1. **Static browser application** — `index.html`, `app.css`, and `app.js`.
2. **Application-specific lighttpd instance** — serves the files on an isolated
   port and reverse-proxies control requests to the firmware API.
3. **Resident `pluto-radio-api`** — owns tuning, IIO, demodulation, spectrum
   capture, audio telemetry, and the live WAV stream.
4. **Small host-side scripts** — validate, upload, start, stop, remove, and run
   deliberately guarded hardware diagnostics.

For this application the data flow is:

```text
Browser on PC
  |
  | HTTP :8050 (HTML, CSS, JS, control/status requests)
  v
CB scanner lighttpd on Pluto
  |
  | reverse proxy to 127.0.0.1:8081
  v
pluto-radio-api -> IIO/RF/DSP/audio telemetry

Browser audio element
  |
  | HTTP :80 /radio/audio/live.wav?continuous=true
  v
firmware lighttpd -> live WAV stream
```

The live audio stream intentionally bypasses the application lighttpd proxy.
The older lighttpd build on the Pluto can buffer an unbounded proxied media
response. Short JSON control requests work through the isolated proxy, while
the continuous WAV response is reliable through the main firmware origin.

## 2. Project layout

Use a compact, predictable layout:

```text
application-name/
  README.md
  DEVELOPMENT_DEPLOYMENT_PLAYBOOK.md
  Makefile
  www/
    index.html
    app.css
    app.js
  deploy/
    deploy.sh
    undeploy.sh
    setup-pluto-auth.sh
    lighttpd-application.conf.in
    S82lighttpd-application
  tests/
    test_project.py
  tools/
    run_hardware_diagnostic.sh
```

Keep the deployed UI dependency-free where practical. The scanner uses no
package manager, JavaScript framework, Internet font, CDN, or build-time asset
pipeline. This matters because the Pluto and the operator PC may be used on an
isolated network.

## 3. Windows, MSYS2, and Docker development environment

The proven host environment is:

- Windows;
- MSYS2 UCRT64 for Bash scripts and Unix command-line tools;
- MSYS2 UCRT64 Node.js for JavaScript syntax checks;
- Docker Desktop in Linux-container mode for ARM cross-compilation and full
  firmware builds;
- SSH/SCP access to the Pluto.

### 3.1 Install MSYS2 tools

Install MSYS2, open the **MSYS2 UCRT64** terminal, update the package database,
and install the tools used by the application workflow:

```bash
pacman -Syu
pacman -S --needed git make python openssh sshpass curl perl mingw-w64-ucrt-x86_64-nodejs
```

If the initial `pacman -Syu` asks to close the terminal, close it, reopen the
UCRT64 terminal, run `pacman -Syu` again, and then install the packages.

Confirm the environment:

```bash
uname -a
bash --version
python3 --version
make --version
ssh -V
curl --version
node --version
```

The scanner itself is static and does **not** require Docker or an ARM compiler.
MSYS2 is enough to test and upload it. Docker becomes necessary only when an
application contains a native ARM executable or requires firmware changes.

### 3.2 Invoke the correct Bash from Windows

Do not rely on plain `bash` from PowerShell or automated Windows tooling. On
this machine it can resolve to Windows' WSL launcher even when no usable WSL
distribution exists. Invoke MSYS2 explicitly:

```powershell
& 'C:\msys64\usr\bin\bash.exe' -lc 'export PATH="/ucrt64/bin:/usr/bin:/bin:$PATH"; pwd'
```

For interactive work, opening the UCRT64 shortcut is simpler. For automated
work, set a writable Windows `HOME` and `TMPDIR` in PowerShell **before** MSYS2
starts:

```powershell
$env:HOME = 'C:\Users\jim\AppData\Local\pluto-build-home'
$env:TMPDIR = $env:HOME
New-Item -ItemType Directory -Force -Path $env:HOME | Out-Null
& 'C:\msys64\usr\bin\bash.exe' -lc 'export PATH="/ucrt64/bin:/usr/bin:/bin:$PATH"; cd "/c/Users/jim/OneDrive/Documents/Satellite Tracker/pluto_cb_scanner"; make test'
```

When an automation sandbox provides a known writable working directory, use
that directory instead of `AppData\Local`. Setting `HOME` only inside
`bash -lc` is too late because MSYS2 startup may already have attempted to
create its default home directory.

### 3.3 Path and quoting rules

Windows-to-Bash quoting caused a disproportionate number of avoidable failures.
Use these rules:

- Prefer running a checked-in Bash script over placing a long command inside
  PowerShell -> `bash -lc` -> Python or SSH quoting.
- Do not put complex paths with spaces inside nested inline shell commands.
- From an interactive MSYS2 terminal, quote the path normally:

  ```bash
  cd "/c/Users/jim/OneDrive/Documents/Satellite Tracker/pluto_cb_scanner"
  ```

- For deeply nested automated commands, use a small helper script or a verified
  DOS short path.
- The verified short MSYS path for the firmware checkout is:

  ```text
  /c/Users/jim/OneDrive/DOCUME~1/PLUTOF~1
  ```

- Set the tool path explicitly when the caller's environment is uncertain:

  ```bash
  export PATH="/ucrt64/bin:/usr/bin:/bin:$PATH"
  ```

- Pin `/usr/bin/bash`, `/usr/bin/grep`, `/usr/bin/python3`, or
  `/ucrt64/bin/node.exe` in scripts when
  Windows/MSYS tool ambiguity matters.
- Use the MSYS2 UCRT64 Node package from inside MSYS2. Do not route an unrelated
  Windows `node.exe` through MSYS2 when that installation may redirect through
  WSL.

### 3.4 Docker Desktop setup

Install Docker Desktop, select Linux containers, and verify it from MSYS2
UCRT64:

```bash
docker version
```

If MSYS2 cannot find it, the project build scripts fall back to:

```text
/c/Program Files/Docker/Docker/resources/bin/docker.exe
```

When passing Windows bind mounts through MSYS2, set `MSYS_NO_PATHCONV=1` so
MSYS2 does not rewrite container paths such as `/work`, `/host`, or `/dl`.

## 4. Development guardrails

These rules capture the boundaries used while developing and testing this app.
They should be copied into other Pluto projects and adjusted only deliberately.

### Repository and file guardrails

- Treat existing changes and untracked captures as user-owned. Never clean,
  reset, overwrite, or bundle unrelated work into an application change.
- Inspect repository status before editing and before committing.
- Use narrowly scoped files and application-specific install paths.
- Do not modify the firmware dashboard, port 80 service, or another app merely
  to deploy a new UI.
- Keep generated captures, PCM, IQ, WAV, build products, credentials, and
  temporary deploy stages out of source control.
- Use LF line endings for shell scripts, Buildroot inputs, DTS, and firmware
  configuration files. Run hygiene checks before a firmware build.
- Give every app a complete undeploy path that removes only its owned files.

### Shell and temporary-file guardrails

- Use `set -euo pipefail` in Bash operational scripts.
- Validate environment variables before using them in ports, paths, or remote
  commands.
- Prefer literal, application-specific removal targets. Never run a recursive
  delete against a computed broad path, `$HOME`, a repository root, or `/`.
- Use `mktemp -d` and a trap for temporary deployment stages.
- Do not assume MSYS2 `/tmp` is writable in an automated sandbox. Set `TMPDIR`
  to a verified writable MSYS path.
- Do not create validation scratch files inside the firmware repository merely
  because the validation reads that repository.
- Avoid nested PowerShell/Bash/SSH command substitutions. Put multi-step local
  or Pluto maintenance in a helper script.

### Python and validation guardrails

- Prefer dependency-free validation when the checks only inspect static files.
- For read-only firmware Python syntax checks, parse the source with `ast.parse`
  instead of `py_compile`; `py_compile` writes `.pyc` files.
- Verify both the local file and the served/deployed file. A correct source tree
  does not prove the Pluto or browser is using it.
- Run cheap checks before expensive ones: syntax, static tests, deploy preflight,
  upload, HTTP health, live RX, and finally guarded TX.

### Radio and firmware guardrails

- Assume one shared RF/IIO owner. Stop competing clients before spectrum,
  audio, loopback, or deployment tests.
- Keep receive-only apps structurally free of TX calls.
- Require an explicit confirmation variable for every script that transmits.
- Require a suitable attenuator and no TX antenna for wired loopback.
- Bound TX duration, amplitude, and gain in the script rather than accepting
  arbitrary unsafe command-line defaults.
- Prefer firmware API operations to direct IIO/sysfs manipulation.
- Keep safety policy and generally reusable DSP behavior in firmware.
- A web-only deploy is insufficient after changing native application code,
  firmware services, profiles, proxy logic, or DSP code.
- After live testing, stop the receiver/transmitter and leave the board in a
  known state.

### Browser and stream guardrails

- Treat the audio reader as part of backend lifecycle management.
- Do not detach the WAV reader before asking the backend to stop.
- Do not restart a backend for a control that can be applied locally or through
  an in-place retune.
- Debounce restart-only sliders and guard async work with a generation token.
- Do not label a backend healthy solely because its process is `running`;
  confirm PCM counters, IIO refills, measured rate, and error state.
- Account for autoplay: start audio within the operator's scan/channel click.
- Hard-refresh after deployment and confirm that the served JavaScript contains
  the expected change.

### Docker and firmware-build guardrails

- Use Docker volumes for Linux build trees, downloads, and compiler cache.
  Avoid putting Buildroot's active tree directly on OneDrive/NTFS.
- The firmware wrapper expects `/host` to be the host checkout and `/work/src`
  to be the persistent Linux source tree. Do not bind the host repo to
  `/work/src`.
- Do not assume an existing container has the expected mounts; inspect it or
  create a purpose-built container with the documented mount layout.
- Use a unique output directory and package label for experimental firmware so
  known-good release artifacts are not overwritten.
- When adding a firmware file, add it to every copy/install/hygiene surface:
  the container wrapper, Buildroot post-build install, permissions, and
  validation lists.
- Persistent Buildroot targets retain stale files. Removing a source install
  rule may require explicit target cleanup and verification of absence.
- Do not use Windows Python to create the ext4 SD release image. Run packaging
  in Linux/Docker with `mke2fs` and related filesystem tools available.
- Do not publish or flash until artifact hashes, rootfs contents, target
  architecture, and package contents have been verified.

## 5. Development process

### 5.1 Start by defining the firmware contract

Before writing the UI, list the exact firmware operations the application
needs. The scanner contract includes:

- health: `GET /system/health`
- start audio: `POST /radio/audio/start`
- retune an existing audio session: `POST /radio/audio/retune`
- audio telemetry: `GET /radio/audio/status`
- continuous audio: `GET /radio/audio/live.wav?continuous=true`
- spectrum capture: `POST /radio/spectrum/snapshot`
- release the shared radio: `POST /radio/stop`
- bounded diagnostic: `POST /radio/loopback/demod`

For another application, record:

- endpoint and HTTP method;
- request fields, units, valid ranges, and defaults;
- response fields used by the UI;
- whether the operation can run while another stream owns IIO;
- whether a control can be changed in place or requires a backend restart;
- whether the endpoint can transmit;
- how the application releases the radio.

Avoid adding direct sysfs, `iio_*`, or process-management commands to the
browser application when the firmware already provides the operation. If the
API is missing a generally useful capability, add it to the firmware once and
keep the app as an API client.

### 5.2 Establish hardware ownership and safety boundaries

The Pluto has one shared RF chain. Treat the radio API as a single-owner
resource even if several web applications are installed.

For every new application:

- state clearly whether it is receive-only or transmit-capable;
- never call TX endpoints from a receive-only app;
- make the Stop button call `/radio/stop`;
- stop or replace an old session in a controlled order;
- explain that another radio application may be retuned or displaced;
- put live-TX diagnostics in a separate guarded script, not in an ordinary UI
  control;
- require explicit confirmation and safe attenuation for every diagnostic that
  transmits.

The scanner's structural test rejects `/radio/tx` and `TX_` integration tokens
in the UI so its receive-only boundary is checked automatically.

### 5.3 Build the smallest usable vertical slice

The most efficient implementation order was:

1. Create a static page with one frequency/channel control and status text.
2. Add a common `api()` wrapper that parses JSON and exposes firmware errors.
3. Verify `GET /system/health` through the application proxy.
4. Start one known receive profile with `/radio/audio/start`.
5. Attach the browser audio element to the continuous WAV endpoint.
6. Poll `/radio/audio/status` and display real telemetry.
7. Add in-place retuning.
8. Add scan logic, settings, and compact UI controls.
9. Add deployment and removal scripts.
10. Add spectrum-based optimization and live control updates only after the
    one-channel path was stable.

This order isolates API, audio, browser autoplay, and scanning problems instead
of debugging them simultaneously.

### 5.4 Separate control types

Classify every UI control before wiring its event listener:

| Control type | Example | Update method |
|---|---|---|
| Browser-local | hold time, candidate time | Read directly by the active scan loop |
| Telemetry-local | squelch threshold | Compare current RMS to slider and mute/unmute locally |
| Firmware-retunable | RX hardware gain, frequency | Call `/radio/audio/retune` without replacing the stream |
| DSP-startup-only | decoded audio output gain | Debounce, stop cleanly, then restart on the active channel |

Do not restart the backend merely because a slider moved. First determine
whether the change can be handled locally or by the firmware retune endpoint.

The scanner runs firmware squelch at its `-100 dBFS` floor. It compares live
`audio.rms_level` with the operator's threshold and changes the browser audio
element's `muted` property. This makes the squelch slider immediate and avoids
breaking the IIO/WAV stream.

### 5.5 Order unavoidable stream replacement safely

An earlier approach detached the browser WAV reader and then stopped the audio
backend. That could leave the firmware writer with a broken pipe and report
`audio_backend_stream_failed`.

For a control that truly requires replacement, use this order:

1. Temporarily pause status polling/control updates.
2. Call `POST /radio/stop` while the old WAV reader is still attached.
3. Mark the old app session inactive.
4. Pause the audio element, remove its source, and call `load()`.
5. Allow a short settling interval.
6. Check that a newer user action has not superseded this update.
7. Start the backend on the current channel with the new setting.
8. Reattach/play the stream and resume status polling.

Use a generation counter or cancellation token around asynchronous scan and
restart operations. Without it, an old promise can retune the radio after the
operator has pressed Stop or selected another channel.

### 5.6 Treat browser audio activation as part of the user action

Browsers may block audible media playback unless it follows a click. In this
application, Full Scan and every channel button both start/retune the backend
and enable audio. If the first attempt is blocked, the app leaves the stream
ready and asks the user to press the same button again.

Practical rules:

- assign the expected WAV URL before calling `play()`;
- use the scan/channel click as the media activation event;
- bootstrap the FIFO muted when necessary, then unmute from the user action;
- do not expect PCM or RMS telemetry until a reader is consuming the FIFO;
- distinguish “backend running” from “browser receiving PCM” in status text;
- clear the audio element when changing between real and simulated modes.

### 5.7 Persist only operator settings

Use `localStorage` for non-sensitive settings such as gains, thresholds, hold
time, and simulation mode. Do not store Pluto credentials in browser storage.
Load persisted values defensively because old releases may contain missing or
out-of-range fields.

## 6. Scanner-specific development decisions worth reusing

### Full-band survey instead of linear scanning

The scanner initially stepped through all 40 channels. It now:

1. stops the audio stream so spectrum capture can own the shared RX IIO device;
2. requests one 480 kHz, 512-bin snapshot covering the entire CB band;
3. maps canonical `power_dbfs` bins to the legal channel frequencies;
4. selects the strongest channel;
5. starts audio directly on that channel;
6. repeats the survey if the candidate does not open squelch.

This pattern applies to any application choosing among many frequencies inside
one practical capture span. Use one spectrum snapshot when its bin width is
fine enough to distinguish candidates; otherwise divide the range into a small
number of non-overlapping snapshots.

### Keep displayed and hardware frequencies distinct

The UI displays the real 27 MHz CB frequency. The firmware profile expects the
translated LO frequency for the +125 MHz upconverter:

```text
hardware frequency = displayed frequency + upconverter offset
```

For any converter-based application, keep these values explicitly named. Never
silently reuse one variable for both RF domains. Put the offset in the profile
or a clearly documented application constant, and test a known channel.

### Use canonical channel tables

Do not calculate CB channel frequencies from channel number because channels
23, 24, and 25 are non-monotonic. Store and test the complete authoritative
table. The same rule applies to memory channels, repeaters, satellite bands,
and any plan containing exceptions.

## 7. Host-side scripting

Scripts use Bash and are run from MSYS2 UCRT64 or Git Bash on Windows. Start
every operational script with:

```bash
#!/bin/bash
set -euo pipefail
```

Use environment variables for target-specific values and safe defaults:

```bash
PLUTO_HOST="${PLUTO_HOST:-192.168.2.1}"
PLUTO_USER="${PLUTO_USER:-root}"
PORT="${PORT:-8050}"
API_PORT="${API_PORT:-8081}"
```

Resolve paths relative to the script rather than the shell's current directory:

```bash
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
```

### Credential setup

Run once:

```bash
./deploy/setup-pluto-auth.sh
```

The preferred path installs and verifies an Ed25519 SSH key. The fallback
stores `PLUTO_PASS` in a project-scoped configuration file with restrictive
permissions for use by `sshpass`. Credentials are never committed or copied
into the web document root.

### Deployment preflight

The deploy script verifies all of the following before changing remote files:

- local HTML, CSS, JavaScript, config template, and init script exist;
- `PORT` and `API_PORT` are numeric, valid, and different;
- SSH access works;
- lighttpd is installed;
- the resident firmware API health endpoint returns `ok`;
- the chosen application port is free or owned by the prior instance of this
  same application.

Run the read-only preflight first:

```bash
./deploy/deploy.sh --check-only
```

For a different Pluto or application port:

```bash
PLUTO_HOST=192.168.3.1 PORT=8051 ./deploy/deploy.sh --check-only
```

### Configuration rendering

Keep target ports as tokens in the checked-in lighttpd template:

```text
server.port = @PORT@
...
"/radio" => host 127.0.0.1, port @API_PORT@
```

Render it into a temporary staging directory. Do not modify the checked-in
template during deployment. The scanner uses `mktemp -d` and removes the stage
directory through a shell trap.

### Upload and service installation

The scanner deployment sequence is:

1. verify JFFS2 is writable and the SD data partition is mounted at `/media`;
2. build a self-contained installer with the selected application/API ports;
3. upload the installer atomically to `/media/pluto_cb_scanner/install`;
4. run that same installer on the Pluto;
5. stop the prior persistent or legacy scanner service;
6. copy web/config/service files to `/mnt/jffs2/pluto_cb_scanner`;
7. preserve any pre-existing autorun and install the shared `autorun.d`
   dispatcher plus scanner fragment;
8. migrate away from the former rootfs-only scanner files;
9. validate configuration with `lighttpd -tt`;
10. start the persistent application service;
11. verify the web page, API proxy, PID, and service process.

The actual command is:

```bash
./deploy/deploy.sh
```

Install files without starting the service when diagnosing startup:

```bash
./deploy/deploy.sh --no-start
```

The final health checks run on the Pluto itself, which distinguishes a service
or proxy problem from a host-PC networking problem.

### Isolated installation

Each app should own unique resources. This scanner owns only:

```text
/mnt/jffs2/pluto_cb_scanner
/mnt/jffs2/autorun.d/82-cb-scanner.sh
/tmp/pluto_cb_scanner
/media/pluto_cb_scanner
```

Do not overwrite `/www`, the port-80 lighttpd configuration, the firmware API,
or another application's service files. Persistent small code and configuration
belong under `/mnt/jffs2`; PID files, logs, locks, and mutable runtime state
belong under `/tmp`; installation scripts and large read-only assets belong
under `/media` on the SD card.

The firmware sources one `/mnt/jffs2/autorun.sh`. The scanner therefore installs
a dispatcher and runs every `/mnt/jffs2/autorun.d/*.sh` fragment in its own
subshell. A pre-existing monolithic autorun is retained as
`50-preexisting-autorun.sh`, so the scanner can coexist with the Satellite
Tracker and an `exit` in one startup script cannot suppress another app.

The retained SD package is also the repair path:

```sh
cd /media/pluto_cb_scanner/install
./install-from-sd.sh --start
```

### Removal and rollback

Deployment is incomplete without an exact inverse. Stop without deleting:

```bash
./deploy/undeploy.sh --stop-only
```

Stop and remove only this application's owned resources:

```bash
./deploy/undeploy.sh
```

Keep deletion targets literal and application-specific. Never derive a broad
remote removal path from an unchecked environment variable.

## 8. Docker build instructions

There are three different build cases. Choose the smallest one that matches the
change; do not run a firmware build for a static web edit.

### 8.1 Static browser application: no Docker build

The CB scanner consists only of static web assets and Pluto-side service files.
Use MSYS2 UCRT64 for the complete check and upload sequence:

```bash
node --check www/app.js
make test
./deploy/deploy.sh --check-only
./deploy/deploy.sh
```

This takes seconds and does not modify the firmware image.

### 8.2 Native ARM application: cross-compile in Docker

Use this workflow when another application includes a C/C++ binary that runs
on the Pluto but does not require a full firmware rebuild.

The Satellite Tracker checkout contains the working wrapper and Dockerfile:

```text
tools/build_cross_image.sh
tools/build_pluto_v0_39.sh
docker/Dockerfile.cross
```

From the **MSYS2 UCRT64** terminal:

```bash
cd "/c/Users/jim/OneDrive/Documents/Satellite Tracker"
cp -n .pluto.env.example .pluto.env
```

Edit `.pluto.env` locally and never commit it. Its important build setting is:

```bash
PLUTO_CROSS_IMAGE=pluto-adsb-tracker-cross:v0.39
```

Build and verify the cross-compile image the first time, or after changing its
Dockerfile:

```bash
./tools/build_cross_image.sh
```

Force a completely uncached image build only when necessary:

```bash
./tools/build_cross_image.sh --no-cache
```

Build the ARM application using the existing image:

```bash
./tools/build_pluto_v0_39.sh
```

Clean the application objects first:

```bash
./tools/build_pluto_v0_39.sh --clean
```

Rebuild the toolchain image and then compile:

```bash
./tools/build_pluto_v0_39.sh --rebuild-image --clean
```

The wrapper:

- converts the checkout to a Docker-compatible Windows bind path;
- disables MSYS path conversion for the Docker invocation;
- mounts the source at `/work`;
- selects `arm-linux-gnueabihf-gcc`;
- uses the Pluto v0.39 sysroot at `/opt/pluto/staging`;
- builds, strips, and copies the result to `dist/`.

Expected output:

```text
dist/pluto_sat_tracker
```

Verify the produced file is ARM, not a Windows or x86-64 executable:

```bash
file dist/pluto_sat_tracker
ls -lh dist/pluto_sat_tracker
```

For automated Codex execution, set a writable environment before starting the
explicit MSYS2 executable. This PowerShell fragment is only a Windows launcher;
all build work remains inside MSYS2:

```powershell
$env:HOME = 'C:\Users\jim\AppData\Local\pluto-build-home'
$env:TMPDIR = $env:HOME
New-Item -ItemType Directory -Force -Path $env:HOME | Out-Null
& 'C:\msys64\usr\bin\bash.exe' -lc 'export PATH="/ucrt64/bin:/usr/bin:/bin:$PATH"; cd "/c/Users/jim/OneDrive/Documents/Satellite Tracker"; tools/build_pluto_v0_39.sh --clean'
```

If Docker Desktop state is unavailable inside an automation sandbox, run this
known wrapper in an environment authorized to access Docker Desktop. Do not
diagnose sandbox-denied Docker state as a broken Dockerfile.

### 8.3 Full Pluto firmware: persistent Linux Docker volumes

Use the full firmware workflow only for changes to the firmware API, DSP,
Buildroot packages, profiles, boot services, kernel/device tree, or packaged
dashboard.

The firmware checkout is:

```text
C:\Users\jim\OneDrive\Documents\Pluto Firmware
```

The proven container layout is:

| Container path | Source | Purpose |
|---|---|---|
| `/host` | Host firmware checkout | Current edited files and final artifacts |
| `/work` | `pluto-fw-async-work-0611b` volume | Persistent Linux build workspace |
| `/work/src` | Inside `/work` | Active firmware source/build tree |
| `/dl` | `pluto-fw-dl` volume | Persistent Buildroot downloads |
| `/ccache` | `pluto-fw-ccache` volume | Persistent compiler cache |

The persistent volume must already contain the prepared source tree at
`/work/src`. The wrapper deliberately copies the supported edited files from
`/host` to that Linux tree. Do not bind the OneDrive checkout directly over
`/work` or `/work/src`.

#### Host-side validation

From MSYS2, choose a verified writable temporary directory and run the cheap
checks before starting Docker:

```bash
export PATH="/ucrt64/bin:/usr/bin:/bin:$PATH"
export TMPDIR="/c/Users/jim/AppData/Local/pluto-fw-tmp"
mkdir -p "$TMPDIR"
cd /c/Users/jim/OneDrive/DOCUME~1/PLUTOF~1
scripts/check-pluto-build-hygiene.sh
scripts/validate-pluto-radio-api.sh
```

The hygiene script checks shell/Python syntax, CRLF contamination, required
files, web/API architecture, CPU/FPU configuration, and retained build assets.

#### Container preflight

Confirm the mounts and persistent source tree without building:

```bash
MSYS_NO_PATHCONV=1 docker run --rm \
  -v "$(pwd):/host" \
  -v pluto-fw-async-work-0611b:/work \
  -v pluto-fw-dl:/dl \
  -v pluto-fw-ccache:/ccache \
  -w /work/src \
  -e HOME=/tmp \
  -e BR2_DL_DIR=/dl \
  -e CCACHE_DIR=/ccache \
  -e PLUTO_BUILD_PREFLIGHT_ONLY=1 \
  pluto-fw-v039 \
  bash -lc '/host/scripts/container-build-ethernet-async.sh'
```

If this reports that `/work/src` is missing, stop. The persistent workspace
must be initialized using the firmware repository's bootstrap process; do not
replace it with the NTFS host checkout.

#### Debug firmware build

Use a unique output path for development builds:

```bash
MSYS_NO_PATHCONV=1 docker run --rm \
  -v "$(pwd):/host" \
  -v pluto-fw-async-work-0611b:/work \
  -v pluto-fw-dl:/dl \
  -v pluto-fw-ccache:/ccache \
  -w /work/src \
  -e HOME=/tmp \
  -e BR2_DL_DIR=/dl \
  -e CCACHE_DIR=/ccache \
  -e BUILD_MODE=debug \
  -e PACKAGE_LABEL=development-debug \
  -e OUT_DIR=/host/build-development-debug \
  pluto-fw-v039 \
  bash -lc '/host/scripts/container-build-ethernet-async.sh'
```

Debug mode rebuilds the audio DSP package, creates flashable firmware and the
SD image by default, and skips the complete release ZIP/checksum package unless
explicitly requested.

#### Full release firmware build

Once debug validation passes, build into a new release-specific directory:

```bash
MSYS_NO_PATHCONV=1 docker run --rm \
  -v "$(pwd):/host" \
  -v pluto-fw-async-work-0611b:/work \
  -v pluto-fw-dl:/dl \
  -v pluto-fw-ccache:/ccache \
  -w /work/src \
  -e HOME=/tmp \
  -e BR2_DL_DIR=/dl \
  -e CCACHE_DIR=/ccache \
  -e BUILD_MODE=release \
  -e PACKAGE_LABEL=my-release-label \
  -e OUT_DIR=/host/build-my-release-label \
  pluto-fw-v039 \
  bash -lc '/host/scripts/container-build-ethernet-async.sh'
```

Replace `my-release-label` consistently. Do not point `OUT_DIR` at a known-good
release directory.

The wrapper normally produces firmware/DFU artifacts, an SD image, retained
verification files, a complete ZIP, a build manifest, and SHA-256 hashes.
Review the final artifact listing and the extracted DTB verification printed by
the build.

#### SD-image prerequisites

The default build creates `pluto-sdcard.img`. The OEM seed directory must
contain at least:

```text
BOOT.bin
uEnv.txt
devicetree.dtb
```

Release packaging may additionally expect the matching kernel/ramdisk assets.
The default retained seed location is:

```text
build-assets/pluto-plus-clg400/oem-sd
```

Set `SD_OEM_DIR` only when intentionally using another verified seed. Set
`BUILD_SD_IMAGE=0` only when an SD image is explicitly out of scope.

If release packaging is run separately, run it in Docker/Linux rather than
Windows Python and pass the Linux OEM path explicitly. Example:

```powershell
docker run --rm `
  -v 'C:\Users\jim\OneDrive\Documents\Pluto Firmware:/host' `
  -v 'C:\tmp:/ctmp' `
  pluto-fw-v039 `
  /bin/bash -lc 'cd /host && python3 tools/make_bakstaaj_release.py --version VERSION --source-dir SOURCE_DIR --oem-dir /ctmp/oem-pluto-sd'
```

Replace `VERSION` and `SOURCE_DIR`; verify the OEM folder first. A failed
packaging attempt can leave a partial release folder and ZIP, so inspect and
remove only those exact partial outputs before retrying.

#### Firmware artifact validation

Before flashing or publishing:

```bash
cd build-my-release-label
sha256sum -c SHA256SUMS.txt
file pluto.frm pluto.dfu zImage rootfs.cpio.gz
unzip -l 'plutosdr-fw-plutoplus-*-complete.zip'
```

Also verify, as applicable:

- the expected API/profile/service files exist in the generated rootfs;
- removed legacy files are absent, not merely absent from source install rules;
- the output identifies the intended ARM target and Pluto Plus device tree;
- the SD image and complete ZIP are non-empty and match their hashes;
- `BUILD_MANIFEST.txt` describes the actual build and installation path;
- the debug build has been exercised on hardware before producing the release.

## 9. Testing process

Use several test layers. Each answers a different question.

### Layer 1: JavaScript syntax

Run after editing `app.js`:

```bash
node --check www/app.js
```

This catches parse errors before uploading.

### Layer 2: dependency-free structural tests

Run:

```bash
make test
```

or directly:

```bash
python3 tests/test_project.py
```

The scanner test intentionally uses only the Python standard library. It
checks high-value invariants rather than pixel layout:

- all 40 unique FCC channels and the 23/24/25 exception;
- required firmware endpoints and profile;
- translated frequency submission;
- receive-only boundary;
- spectrum survey dimensions and strongest-bin selection;
- non-linear scan behavior;
- in-place RX gain update;
- browser-local squelch and safe DSP restart ordering;
- continuous WAV URL behavior;
- browser autoplay/PCM handling;
- no external web fonts or mojibake;
- parameterized, isolated lighttpd deployment;
- remote configuration and health validation;
- symmetric undeployment;
- explicit confirmation on the live-TX diagnostic.

For another application, encode its non-negotiable architectural and safety
decisions in this test. These checks are especially useful for static apps
where a conventional unit-test framework would add more machinery than value.

### Layer 3: local static-file smoke test

Run:

```bash
make serve
```

Open:

```text
http://127.0.0.1:8050/
```

This validates page loading, layout, controls, local settings, console errors,
and offline assets. Radio requests will not work unless the API base is made
reachable, so do not confuse this with live-device validation.

### Layer 4: deployment preflight

Run:

```bash
./deploy/deploy.sh --check-only
```

This checks connectivity, firmware health, dependencies, port ownership, and
local deploy assets without changing the Pluto.

### Layer 5: deployed HTTP verification

After uploading, verify from the host:

```bash
curl --fail http://192.168.2.1:8050/
curl --fail http://192.168.2.1:8050/app.js
curl --fail http://192.168.2.1:8050/system/health
curl --fail http://192.168.2.1:8050/radio/status
```

Check that the served JavaScript contains the new feature, not just that the
local file changed. A stale browser page can continue executing old JavaScript
after a successful deployment; use a hard refresh (`Ctrl+F5`) when validating
new behavior.

### Layer 6: live RX behavior

With the correct antenna/converter path installed:

1. stop other Pluto radio clients;
2. open the application;
3. click a channel and confirm backend state becomes `running`;
4. confirm `pcm_bytes` and `iio_refills` increase while audio plays;
5. confirm `rms_level` updates;
6. change an in-place control and confirm the backend PID/restart count remains
   appropriate;
7. move squelch and confirm no backend error or restart occurs;
8. run a full survey and confirm it chooses the strongest candidate;
9. press Stop and confirm the radio is released.

Useful status fields include:

```text
state, phase, backend, pid, restart_count, last_error,
pcm_bytes, pcm_measured_rate_hz, iio_refills, rms_level,
squelch_state, controls, requested_frequency_hz, actual_frequency_hz
```

### Layer 7: guarded cabled loopback diagnostic

Simulation and physical loopback answer different questions. Simulation checks
browser delivery without RF. A cabled test exercises TX, RX, and demodulation.

Only after installing adequate attenuation and removing any TX antenna:

```bash
CONFIRM_LIVE_TX=YES ./tools/run_cb_loopback_test.sh
```

The script uses a short duration, low TX amplitude, and low TX gain. It refuses
to run without the exact confirmation variable. Preserve this fail-closed
pattern in every transmit-capable diagnostic.

Do not treat a Boolean `passed` result alone as proof that an external cable is
connected. Direct on-board leakage can be detected. Compare connected and
disconnected measurements such as `tone_dbfs`, `rx_rms_dbfs`, and
`tone_snr_db`.

## 10. Standard build, test, and upload sequence

Run the workflow from MSYS2 UCRT64:

```bash
cd "/c/Users/jim/OneDrive/Documents/Satellite Tracker/pluto_cb_scanner"

node --check www/app.js
make test
./deploy/deploy.sh --check-only
./deploy/deploy.sh

curl --fail http://192.168.2.1:8050/system/health
curl --fail http://192.168.2.1:8050/radio/status
```

Then hard-refresh the browser and perform the live RX checklist. This is the
normal application upload path; it does not rebuild or flash firmware.

## 11. When a firmware change is required

Keep UI-only deployments separate from firmware changes.

A firmware change is appropriate when:

- a required operation is missing from `pluto-radio-api`;
- low-level IIO or DSP behavior is wrong;
- a capability should be shared by several apps;
- safety policy must be enforced below the browser;
- telemetry is absent or cannot accurately be derived client-side.

The development sequence should then be:

1. specify the API change and backward-compatible behavior;
2. implement and test it in the Pluto Firmware repository;
3. validate it against the firmware's API tests;
4. deploy a development overlay or build/reflash firmware using that repo's
   documented process;
5. exercise the endpoint directly with `curl`;
6. update the browser app to use it;
7. rerun both firmware and application tests;
8. document the minimum required firmware version/profile.

Do not hide a firmware dependency inside an application upload script. An app
should either work against the stated firmware contract or report a clear
compatibility error.

## 12. Troubleshooting guide

### “No PCM telemetry”

Likely causes:

- the browser did not begin consuming the WAV stream;
- autoplay blocked `play()`;
- the stream URL incorrectly uses the buffering application proxy;
- the backend is running but no FIFO reader is attached.

Checks:

- click Full Scan or the desired channel again;
- inspect browser media/console errors;
- confirm the audio source points to port 80;
- inspect `pcm_bytes`, `pcm_measured_rate_hz`, and `iio_refills`;
- fetch `/radio/audio/status` directly.

### `audio_backend_stream_failed` after changing a control

Likely cause: a UI control restarted or detached the media stream in the wrong
order.

Checks:

- confirm the control really requires a restart;
- prefer local telemetry handling or `/radio/audio/retune`;
- if replacement is unavoidable, stop the backend before detaching the reader;
- debounce rapid slider input;
- pause polling during replacement;
- use a generation check before restarting.

### Backend runs but there is no sound

Separate these cases:

- browser player is muted or autoplay-blocked;
- squelch is locally closed;
- decoded audio RMS is actually zero;
- wrong antenna port or missing upconverter;
- displayed RF frequency was sent without the converter offset;
- audio gain is too low;
- another application retuned the shared radio.

Inspect status before repeatedly restarting the backend. Compare requested and
actual frequency, profile, RX gain, RMS, PCM counters, and the browser mute
state.

### Scanner never stops on a channel

Check:

- RMS telemetry is non-null and changing;
- browser audio is consuming the FIFO;
- the selected squelch threshold is realistic for measured noise;
- the spectrum snapshot covers the intended translated band;
- the channel-to-bin mapping uses canonical spectrum `power_dbfs`;
- the upconverter and antenna path match the firmware profile.

### Deployed behavior looks unchanged

Verify the served asset, then hard-refresh:

```bash
curl --fail http://192.168.2.1:8050/app.js
```

If the served file is current but the UI is not, the browser is running a
cached page. If the served file is old, rerun deployment and inspect its upload
and health-check output.

### Port is already in use

The deployer accepts a listener only when its application PID file identifies
the existing service. Otherwise it fails rather than killing an unknown
process. Choose another port or identify the service deliberately.

## 13. Template checklist for the next application

### Design

- [ ] Define the firmware API contract.
- [ ] Mark the application RX-only or TX-capable.
- [ ] Identify shared IIO ownership conflicts.
- [ ] Separate displayed, translated, LO, and IF frequencies.
- [ ] Classify controls as local, retunable, or restart-only.
- [ ] Define how Stop releases the radio.

### UI

- [ ] Use offline-capable static assets.
- [ ] Start media inside the relevant user click.
- [ ] Show backend, PCM, signal, and error state separately.
- [ ] Add cancellation/generation protection to asynchronous operations.
- [ ] Persist only safe operator settings.
- [ ] Keep compact layouts usable at the target browser size.

### Scripts

- [ ] Add strict-mode deploy and undeploy scripts.
- [ ] Parameterize host, user, app port, and API port.
- [ ] Validate SSH, lighttpd, API health, assets, and port ownership.
- [ ] Render configuration into a temporary directory.
- [ ] Validate remote lighttpd config before start.
- [ ] Perform web and proxy health checks after start.
- [ ] Make removal exactly symmetric and narrowly scoped.
- [ ] Keep credentials outside the repository and web root.

### Tests

- [ ] JavaScript syntax check.
- [ ] Application invariants and safety-boundary checks.
- [ ] Local static-page smoke test.
- [ ] Read-only remote preflight.
- [ ] Served-asset and proxy verification.
- [ ] Live RX telemetry/control checks.
- [ ] Separate, bounded, confirmed TX diagnostic if required.
- [ ] Stop the radio and leave the device in a known state.

### Documentation

- [ ] Hardware and RF path.
- [ ] Required firmware profile/version.
- [ ] Quick start and configurable environment variables.
- [ ] Installed resources and undeploy command.
- [ ] Radio coexistence warning.
- [ ] Simulation limitations.
- [ ] Live-test safety requirements.

## 14. Files in this application to reuse

Use these as working examples:

- `deploy/deploy.sh` — preflight, rendering, upload, validation, startup, and
  post-deploy checks;
- `deploy/undeploy.sh` — narrowly scoped stop/removal path;
- `deploy/setup-pluto-auth.sh` — SSH key or project-scoped password setup;
- `deploy/lighttpd-cb-scanner.conf.in` — isolated static service and API proxy;
- `deploy/S82lighttpd-cb-scanner` — small Buildroot-compatible service wrapper;
- `tests/test_project.py` — dependency-free architectural regression tests;
- `tools/run_cb_loopback_test.sh` — bounded and explicitly confirmed live-TX
  diagnostic;
- `www/app.js` — API wrapper, audio activation, scan cancellation, spectrum
  selection, telemetry-driven squelch, live retune, and controlled restart.

When creating the next application, copy the structure and safety patterns,
then rename every CB-specific remote resource, service, port, profile, channel
table, and test assertion. Do not share PID files, log files, document roots, or
init filenames between applications.
