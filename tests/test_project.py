#!/usr/bin/env python3
"""Dependency-free structural checks for the Pluto CB scanner."""

from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def main() -> int:
    html = (ROOT / "www/index.html").read_text(encoding="utf-8")
    js = (ROOT / "www/app.js").read_text(encoding="utf-8")
    css = (ROOT / "www/app.css").read_text(encoding="utf-8")
    deploy = (ROOT / "deploy/deploy.sh").read_text(encoding="utf-8")
    undeploy = (ROOT / "deploy/undeploy.sh").read_text(encoding="utf-8")
    config = (ROOT / "deploy/lighttpd-cb-scanner.conf.in").read_text(encoding="utf-8")
    service = (ROOT / "deploy/S82lighttpd-cb-scanner").read_text(encoding="utf-8")
    dispatcher = (ROOT / "deploy/autorun-dispatcher.sh").read_text(encoding="utf-8")
    autorun_fragment = (ROOT / "deploy/82-cb-scanner-autorun.sh").read_text(encoding="utf-8")
    sd_installer = (ROOT / "deploy/install-from-sd.sh").read_text(encoding="utf-8")
    target_uninstall = (ROOT / "deploy/uninstall-on-pluto.sh").read_text(encoding="utf-8")
    package_builder = (ROOT / "tools/build_sd_installer.sh").read_text(encoding="utf-8")
    persistent_verify = (ROOT / "tools/verify_persistent_deploy.sh").read_text(encoding="utf-8")
    loopback = (ROOT / "tools/run_cb_loopback_test.sh").read_text(encoding="utf-8")

    match = re.search(r"CB_CHANNELS_HZ\s*=\s*Object\.freeze\(\[(.*?)\]\)", js, re.S)
    require(match is not None, "channel table not found")
    channels = [int(value) for value in re.findall(r"\b\d{8}\b", match.group(1))]
    require(len(channels) == 40, f"expected 40 channels, found {len(channels)}")
    require(len(set(channels)) == 40, "channel frequencies must be unique")
    require(channels[18] == 27_185_000, "channel 19 must be 27.185 MHz")
    require(channels[22:25] == [27_255_000, 27_235_000, 27_245_000], "channels 23-25 plan is incorrect")

    for token in [
        '"CB_AM_HAMITUP"', '"/radio/audio/start"', '"/radio/audio/retune"',
        '"/radio/audio/status"', '/radio/audio/live.wav?continuous=true', '"/radio/stop"'
    ]:
        require(token in js, f"missing firmware integration token {token}")

    require("frequency_hz: frequencyHz" in js, "translated LO is not sent to firmware")
    require("startRequest.output_gain = Number(ui.outputGain.value)" in js, "AM audio boost is not sent to firmware")
    require("FIRMWARE_BASE_OUTPUT_GAIN = 8" in js, "scanner firmware gain baseline is incorrect")
    require("Number(ui.outputGain.value) > FIRMWARE_BASE_OUTPUT_GAIN" in js, "scanner must omit the app gain override at the firmware baseline")
    require('id="outputGain"' in html and 'min="8"' in html and 'value="8"' in html, "AM audio gain baseline/control is missing")
    require("squelch_state" in js and "rms_level" in js, "firmware squelch telemetry is not consumed")
    require("FIRMWARE_SCAN_SQUELCH_DB = -100" in js and "applyBrowserSquelch" in js, "squelch is not applied live without a backend restart")
    require("[ui.squelch, ui.outputGain]" not in js, "squelch still triggers a DSP restart")
    require('apiPost("/radio/spectrum/snapshot"' in js, "full-band spectrum survey is not used")
    require("SURVEY_SPAN_HZ = 480000" in js and "SURVEY_BINS = 512" in js, "full CB band is not captured at channel resolution")
    require("strongestSurveyChannel" in js and "power_dbfs" in js, "strongest channel is not selected from canonical spectrum power")
    require("state.channelIndex = (state.channelIndex + 1)" not in js, "scanner still steps linearly through channels")
    require("releaseAudioForSurvey" in js and 'apiPost("/radio/stop"' in js, "audio IIO stream is not released before spectrum capture")
    require("queueLiveControlUpdate" in js and "applyLiveControls" in js, "active scan controls are not updated live")
    require('apiPost("/radio/audio/retune"' in js, "RX gain does not use live firmware retune")
    require("liveControlNeedsRestart" in js, "DSP startup controls are not restarted safely")
    require('await apiPost("/radio/stop", {})' in js and "liveControlsUpdating" in js, "live DSP restart is not ordered atomically")
    require("window.location.hostname" in js and "audioStreamUrl" in js, "live WAV must bypass the buffering port 8050 proxy")
    require("TX_" not in js and "/radio/tx" not in js, "scanner must remain receive-only")
    require('state.mode = "simulation"' in js, "synthetic PCM mode must not enter the RF scan loop")
    require('audio.backend !== "simulated_pcm"' in js, "synthetic backend selection is not verified")
    require("waitForAudioTelemetry" in js and "No PCM telemetry" in js, "scanner must fail clearly when no WAV reader consumes PCM")
    require("ui.audioPlayer.src = expected" in js, "user click must attach the real audio stream before playback")
    require("primePlayback" not in js, "buttons must not consume media activation before the backend starts")
    require("activateWaitingAudioFromButton" in js, "scan and channel retry clicks must enable a waiting audio stream")
    require("ui.audioPlayer.muted = true" in js and "ui.audioPlayer.muted = false" in js, "strict autoplay requires muted FIFO bootstrap and button unmute")

    for asset in ["app.css", "app.js"]:
        require(asset in html, f"HTML does not reference {asset}")
    require("fonts.googleapis.com" not in html + css, "deployed UI must not require Internet fonts")
    require("\ufffd" not in html + js + css and "â" not in html + js + css, "mojibake detected")

    require("@PORT@" in config and "@API_PORT@" in config, "config template is not parameterized")
    require("/mnt/jffs2/pluto_cb_scanner/www" in config and 'server.port          = @PORT@' in config, "persistent isolated web service config missing")
    require("/tmp/pluto_cb_scanner/lighttpd-cb-scanner.pid" in config, "PID file is not transient")
    require("/tmp/pluto_cb_scanner/lighttpd-cb-scanner-error.log" in config, "logs are not transient")
    require("/www " not in config and 'server.port          = 80' not in config, "config collides with firmware dashboard")
    require("tools/build_sd_installer.sh" in deploy, "deployer does not build the persistent SD package")
    require("/mnt/jffs2/pluto_cb_scanner" in deploy, "deployer does not use persistent JFFS2 storage")
    require("/tmp/pluto_cb_scanner" in deploy, "deployer does not verify transient runtime state")
    require("REMOTE_SD_ROOT=/media/pluto_cb_scanner" in deploy and "REMOTE_INSTALLER=$REMOTE_SD_ROOT/install" in deploy, "deployer does not retain an SD installer")
    require("grep -qs ' /media ' /proc/mounts" in deploy, "deployer does not verify the SD mount")
    require("/system/health" in deploy, "deployer must verify resident API and proxy health")
    require("$APP_ROOT/uninstall.sh --remove-sd" in undeploy, "undeployer does not use the scoped target helper")
    require("rm -rf \"$APP_ROOT\" \"$RUNTIME_ROOT\"" in target_uninstall, "target uninstall does not remove scoped runtime roots")
    require("rm -rf \"$SD_ROOT\"" in target_uninstall, "target uninstall does not remove its SD package")
    require("/www " not in undeploy + target_uninstall, "undeployer could touch firmware dashboard")

    require("APP_ROOT=/mnt/jffs2/pluto_cb_scanner" in service, "service code is not persistent")
    require("RUNTIME_ROOT=/tmp/pluto_cb_scanner" in service, "service state is not transient")
    require('"$DAEMON" -tt -f "$CONF"' in service, "service does not validate configuration before start")
    require("PLUTO_AUTORUN_DISPATCHER_V1" in dispatcher, "persistent autorun dispatcher marker missing")
    require('(\n    . "$script"\n  )' in dispatcher, "autorun fragments are not isolated in subshells")
    require("/mnt/jffs2/pluto_cb_scanner" in autorun_fragment, "scanner autorun fragment is not persistent")
    require("/tmp/pluto_cb_scanner/autorun.log" not in autorun_fragment or "RUNTIME_ROOT=/tmp/pluto_cb_scanner" in autorun_fragment, "autorun log is not transient")
    require("autorun.sh.before-pluto-cb-scanner" in sd_installer, "installer does not preserve a prior autorun")
    require("50-preexisting-autorun.sh" in sd_installer, "installer does not isolate the prior autorun")
    require("rm -rf /www-cb-scanner" in sd_installer, "installer does not migrate the former ephemeral deployment")
    require("output must remain inside the project directory" in package_builder, "package builder does not constrain destructive output")
    require("PERSISTENT_ROOT=/mnt/jffs2/pluto_cb_scanner" in package_builder, "SD package lacks storage metadata")
    require("RUNTIME_ROOT=/tmp/pluto_cb_scanner" in package_builder, "SD package lacks transient storage metadata")
    require("SD_INSTALL_ROOT=/media/pluto_cb_scanner/install" in package_builder, "SD package lacks installer storage metadata")
    require("--restart-test" in persistent_verify, "persistent deployment lacks an autorun restart test")
    require("rm -rf /tmp/pluto_cb_scanner" in persistent_verify, "restart test does not recreate transient state")
    require("/bin/sh /mnt/jffs2/autorun.sh" in persistent_verify, "restart test does not exercise firmware autorun")
    require("test ! -e /www-cb-scanner" in persistent_verify, "persistent verifier does not detect legacy files")
    require("CONFIRM_LIVE_TX" in loopback and '"confirm_live_tx":true' in loopback, "loopback tool lacks explicit TX confirmation")
    require('"rx_profile":"CB_AM_HAMITUP"' in loopback and '"tx_profile":"TX_AUDIO_AM"' in loopback, "CB AM loopback profiles are incorrect")

    print("PASS: 40-channel FCC plan")
    print("PASS: receive-only firmware API integration")
    print("PASS: offline-capable web assets")
    print("PASS: persistent JFFS2/tmp/SD deployment")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except AssertionError as error:
        print(f"FAIL: {error}", file=sys.stderr)
        raise SystemExit(1)
