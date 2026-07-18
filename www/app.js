(() => {
  "use strict";

  const CB_CHANNELS_HZ = Object.freeze([
    26965000, 26975000, 26985000, 27005000, 27015000,
    27025000, 27035000, 27055000, 27065000, 27075000,
    27085000, 27105000, 27115000, 27125000, 27135000,
    27155000, 27165000, 27175000, 27185000, 27205000,
    27215000, 27225000, 27255000, 27235000, 27245000,
    27265000, 27275000, 27285000, 27295000, 27305000,
    27315000, 27325000, 27335000, 27345000, 27355000,
    27365000, 27375000, 27385000, 27395000, 27405000
  ]);
  const PROFILE = "CB_AM_HAMITUP";
  const FIRMWARE_BASE_OUTPUT_GAIN = 8;
  const FIRMWARE_SCAN_SQUELCH_DB = -100;
  const STATUS_POLL_MS = 175;
  const SURVEY_SPAN_HZ = 480000;
  const SURVEY_BINS = 512;
  const CHANNEL_HALF_WIDTH_HZ = 4000;
  const SURVEY_CENTER_OFFSET_HZ = 10000;
  const SETTINGS_KEY = "pluto-cb-scanner-v1";

  const byId = (id) => document.getElementById(id);
  const ui = {
    apiBase: byId("apiBase"), translationHz: byId("translationHz"),
    simulate: byId("simulate"), debugRaw: byId("debugRaw"),
    settingsButton: byId("settingsButton"), settingsPanel: byId("settingsPanel"),
    checkConnection: byId("checkConnection"), connectionDot: byId("connectionDot"),
    connectionLabel: byId("connectionLabel"), channelNumber: byId("channelNumber"),
    sourceFrequency: byId("sourceFrequency"), loFrequency: byId("loFrequency"),
    stateBadge: byId("stateBadge"), levelText: byId("levelText"),
    signalMeter: byId("signalMeter"), scanButton: byId("scanButton"),
    stopReceiverButton: byId("stopReceiverButton"), squelch: byId("squelch"),
    squelchValue: byId("squelchValue"), holdSeconds: byId("holdSeconds"),
    holdValue: byId("holdValue"), dwellMs: byId("dwellMs"),
    dwellValue: byId("dwellValue"), gainDb: byId("gainDb"),
    gainValue: byId("gainValue"), outputGain: byId("outputGain"),
    outputGainValue: byId("outputGainValue"), channelGrid: byId("channelGrid"),
    statusLine: byId("statusLine"), audioPlayer: byId("audioPlayer")
  };

  const state = {
    mode: "idle", // idle | scan | auto_lock | manual_hold | simulation
    channelIndex: 18,
    generation: 0,
    audioStarted: false,
    sessionSignature: "",
    liveControlTimer: null,
    liveControlNeedsRestart: false,
    liveControlsUpdating: false,
    lastAudio: null,
    buttons: []
  };

  const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
  const baseUrl = () => ui.apiBase.value.trim().replace(/\/$/, "");
  const audioStreamUrl = () => {
    const configuredBase = baseUrl();
    if (configuredBase) return `${configuredBase}/radio/audio/live.wav?continuous=true`;
    // The firmware's main lighttpd streams WAV incrementally on port 80. The
    // isolated app server on port 8050 proxies JSON correctly but its older
    // mod_proxy buffers an unbounded response, so media must bypass that proxy.
    const firmwareOrigin = `${window.location.protocol}//${window.location.hostname}`;
    return `${firmwareOrigin}/radio/audio/live.wav?continuous=true`;
  };
  const sourceFrequency = () => CB_CHANNELS_HZ[state.channelIndex];
  const translatedFrequency = () => sourceFrequency() + Number(ui.translationHz.value || 0);
  const sessionSignature = () => [ui.gainDb.value, ui.outputGain.value, ui.simulate.checked].join(":");

  function showStatus(message, error = false) {
    ui.statusLine.textContent = message;
    ui.statusLine.classList.toggle("error", error);
  }

  async function api(path, options = {}) {
    const response = await fetch(baseUrl() + path, {
      ...options,
      headers: options.body ? { "Content-Type": "application/json", ...(options.headers || {}) } : options.headers
    });
    const payload = await response.json().catch(() => null);
    if (!response.ok || !payload || payload.ok === false) {
      const detail = payload && payload.error && (payload.error.message || payload.error.code);
      throw new Error(detail || `HTTP ${response.status}`);
    }
    return payload;
  }

  const apiGet = (path) => api(path);
  const apiPost = (path, body) => api(path, { method: "POST", body: JSON.stringify(body || {}) });

  function readAudioStatus(payload) {
    const audio = payload && (payload.audio || payload);
    return {
      state: audio && audio.state || "unknown",
      squelchState: audio && typeof audio.squelch_state === "string" ? audio.squelch_state : "unknown",
      rms: audio && typeof audio.rms_level === "number" ? audio.rms_level : null,
      pcmBytes: audio && typeof audio.pcm_bytes === "number" ? audio.pcm_bytes : null,
      lastError: audio && audio.last_error || null,
      backend: audio && audio.backend || null
    };
  }

  function rmsToDbfs(rms) {
    return 20 * Math.log10(Math.max(Number(rms), 1e-9));
  }

  function isSignalPresent(audio) {
    if (audio.rms !== null) return rmsToDbfs(audio.rms) > Number(ui.squelch.value);
    if (audio.squelchState === "open") return true;
    if (audio.squelchState === "closed") return false;
    return false;
  }

  function applyBrowserSquelch(audio = state.lastAudio) {
    if (!audio || state.mode === "simulation" || ui.simulate.checked) return;
    if (audio.rms !== null) ui.audioPlayer.muted = !isSignalPresent(audio);
  }

  function strongestSurveyChannel(spectrum) {
    const points = spectrum && Array.isArray(spectrum.points) ? spectrum.points : [];
    const translationHz = Number(ui.translationHz.value || 0);
    const ranked = CB_CHANNELS_HZ.map((frequencyHz, index) => {
      const targetHz = frequencyHz + translationHz;
      const channelPoints = points.filter((point) =>
        Number.isFinite(point.frequency_hz) && Number.isFinite(point.power_dbfs) &&
        Math.abs(point.frequency_hz - targetHz) <= CHANNEL_HALF_WIDTH_HZ
      );
      return {
        index,
        powerDbfs: channelPoints.length ? Math.max(...channelPoints.map((point) => point.power_dbfs)) : -Infinity
      };
    }).sort((left, right) => right.powerDbfs - left.powerDbfs);
    if (!ranked.length || !Number.isFinite(ranked[0].powerDbfs)) {
      throw new Error("firmware spectrum snapshot did not contain CB channel bins");
    }
    return {
      ...ranked[0],
      noiseFloorDbfs: Number.isFinite(spectrum.noise_floor_dbfs) ? spectrum.noise_floor_dbfs : null
    };
  }

  async function releaseAudioForSurvey() {
    if (!state.audioStarted) return;
    await apiPost("/radio/stop", {});
    state.audioStarted = false;
    state.sessionSignature = "";
    ui.audioPlayer.pause();
    ui.audioPlayer.removeAttribute("src");
    ui.audioPlayer.load();
    // Give the external backend time to release its IIO buffer before the
    // bounded spectrum backend opens the same RX device.
    await sleep(100);
  }

  async function surveyStrongestChannel(generation) {
    const translationHz = Number(ui.translationHz.value || 0);
    const lowHz = CB_CHANNELS_HZ[0] + translationHz;
    const highHz = CB_CHANNELS_HZ[CB_CHANNELS_HZ.length - 1] + translationHz;
    // Keep the LO between channel centers so its DC spur cannot make one CB
    // channel appear strongest on every survey.
    const centerHz = Math.round((lowHz + highHz) / 2) + SURVEY_CENTER_OFFSET_HZ;
    showStatus("Surveying the full CB band for the strongest channel.");
    await releaseAudioForSurvey();
    if (generation !== state.generation) return null;
    const payload = await apiPost("/radio/spectrum/snapshot", {
      profile: PROFILE,
      center_frequency_hz: centerHz,
      span_hz: SURVEY_SPAN_HZ,
      bins: SURVEY_BINS,
      top_n: 20,
      gain_db: Number(ui.gainDb.value),
      gain_control_mode: "manual",
      simulate: false
    });
    if (generation !== state.generation) return null;
    const candidate = strongestSurveyChannel(payload.spectrum);
    state.channelIndex = candidate.index;
    render();
    return candidate;
  }

  function updateMeter(audio) {
    const dbfs = audio && audio.rms !== null ? rmsToDbfs(audio.rms) : null;
    ui.levelText.textContent = dbfs === null ? "-- dBFS" : `${dbfs.toFixed(1)} dBFS`;
    const fraction = dbfs === null ? 0 : Math.max(0, Math.min(1, (dbfs + 100) / 80));
    const lit = Math.round(fraction * ui.signalMeter.children.length);
    [...ui.signalMeter.children].forEach((bar, index) => bar.classList.toggle("on", index < lit));
  }

  function render(audio = null) {
    if (audio) state.lastAudio = audio;
    ui.channelNumber.textContent = String(state.channelIndex + 1).padStart(2, "0");
    ui.sourceFrequency.textContent = `${(sourceFrequency() / 1e6).toFixed(3)} MHz`;
    ui.loFrequency.textContent = `LO ${(translatedFrequency() / 1e6).toFixed(3)} MHz`;
    ui.stateBadge.className = "state-badge";
    const labels = { idle: "IDLE", scan: "SCANNING", auto_lock: "LOCKED", manual_hold: "HOLD", simulation: "SIM AUDIO" };
    ui.stateBadge.textContent = labels[state.mode];
    if (state.mode === "scan") ui.stateBadge.classList.add("scan");
    if (state.mode === "auto_lock") ui.stateBadge.classList.add("lock");
    if (state.mode === "manual_hold") ui.stateBadge.classList.add("hold");
    if (state.mode === "simulation") ui.stateBadge.classList.add("hold");
    ui.scanButton.textContent = state.mode === "simulation" ? "Stop Sim Audio" :
      (["scan", "auto_lock"].includes(state.mode) ? "Stop Full Scan" : "Full Scan");
    ui.scanButton.classList.toggle("active", ["scan", "auto_lock", "simulation"].includes(state.mode));
    state.buttons.forEach((button, index) => {
      button.classList.remove("scanning", "locked", "held");
      if (index !== state.channelIndex) return;
      if (state.mode === "scan") button.classList.add("scanning");
      if (state.mode === "auto_lock") button.classList.add("locked");
      if (state.mode === "manual_hold") button.classList.add("held");
      if (state.mode === "simulation") button.classList.add("held");
    });
    updateMeter(audio);
    applyBrowserSquelch(audio || state.lastAudio);
  }

  function startPlayback() {
    const expected = audioStreamUrl();
    if (ui.audioPlayer.getAttribute("src") !== expected) ui.audioPlayer.src = expected;
    // Muted media may start under strict autoplay policies. Once the FIFO is
    // connected, restore audible output; scan/channel clicks also retry this
    // synchronously when a backend is already waiting.
    ui.audioPlayer.muted = true;
    ui.audioPlayer.play().then(() => {
      ui.audioPlayer.muted = false;
      applyBrowserSquelch();
    }).catch((error) => {
      if (error && error.name === "NotAllowedError") {
        showStatus("Audio activation was blocked; click Full Scan or a channel again.", true);
      }
    });
  }

  function activateWaitingAudioFromButton() {
    if (!state.audioStarted) return;
    const expected = audioStreamUrl();
    if (ui.audioPlayer.getAttribute("src") !== expected) ui.audioPlayer.src = expected;
    // On a retry the backend writer is already blocked on the FIFO, so this
    // play() can connect immediately while the scan/channel click still owns
    // the browser's transient media-activation permission.
    ui.audioPlayer.muted = true;
    ui.audioPlayer.play().then(() => {
      ui.audioPlayer.muted = false;
    }).catch((error) => {
      showStatus(`Could not enable receiver audio: ${error.message}`, true);
    });
  }

  async function waitForAudioTelemetry(generation, firstStatus) {
    let audio = firstStatus;
    const deadline = Date.now() + 1800;
    while (generation === state.generation && audio.rms === null && Date.now() < deadline) {
      await sleep(150);
      audio = await getStatus();
    }
    return audio;
  }

  async function tune(index) {
    state.channelIndex = index;
    render();
    const frequencyHz = translatedFrequency();
    const signature = sessionSignature();
    if (!state.audioStarted || state.sessionSignature !== signature) {
      const startRequest = {
        profile: PROFILE,
        frequency_hz: frequencyHz,
        squelch_db: FIRMWARE_SCAN_SQUELCH_DB,
        gain_db: Number(ui.gainDb.value),
        gain_control_mode: "manual",
        simulate: ui.simulate.checked
      };
      // The firmware profile owns the normal AM baseline. Applications only
      // override output_gain when the operator requests boost above it.
      if (Number(ui.outputGain.value) > FIRMWARE_BASE_OUTPUT_GAIN) {
        startRequest.output_gain = Number(ui.outputGain.value);
      }
      await apiPost("/radio/audio/start", startRequest);
      state.audioStarted = true;
      state.sessionSignature = signature;
    } else {
      try {
        await apiPost("/radio/audio/retune", {
          profile: PROFILE,
          frequency_hz: frequencyHz,
          gain_db: Number(ui.gainDb.value),
          gain_control_mode: "manual"
        });
      } catch (_) {
        state.audioStarted = false;
        return tune(index);
      }
    }
    startPlayback();
  }

  async function applyLiveControls() {
    state.liveControlTimer = null;
    const needsRestart = state.liveControlNeedsRestart;
    state.liveControlNeedsRestart = false;
    if (!state.audioStarted) return;
    const generation = state.generation;
    const signature = sessionSignature();
    state.liveControlsUpdating = true;
    try {
      if (needsRestart) {
        // Squelch and decoded-audio gain are process startup controls in the
        // current firmware. Stop the backend cleanly while its WAV reader is
        // still attached; disconnecting the reader first can give the backend
        // EPIPE and leave the RX chain in an error state.
        await apiPost("/radio/stop", {});
        state.audioStarted = false;
        state.sessionSignature = "";
        ui.audioPlayer.pause();
        ui.audioPlayer.removeAttribute("src");
        ui.audioPlayer.load();
        await sleep(100);
        if (generation !== state.generation) return;
        await tune(state.channelIndex);
        if (generation === state.generation) showStatus("Live squelch/audio gain applied to the active channel.");
      } else {
        await apiPost("/radio/audio/retune", {
          profile: PROFILE,
          frequency_hz: translatedFrequency(),
          gain_db: Number(ui.gainDb.value),
          gain_control_mode: "manual"
        });
        if (generation === state.generation && signature === sessionSignature()) {
          state.sessionSignature = signature;
          showStatus(`Live RX gain applied: ${ui.gainDb.value} dB.`);
        }
      }
    } catch (error) {
      showStatus(`Could not apply live controls: ${error.message}`, true);
    } finally {
      state.liveControlsUpdating = false;
    }
  }

  function queueLiveControlUpdate(needsRestart, immediate = false) {
    state.liveControlNeedsRestart = state.liveControlNeedsRestart || needsRestart;
    if (!state.audioStarted) return;
    if (state.liveControlTimer !== null) clearTimeout(state.liveControlTimer);
    state.liveControlTimer = setTimeout(applyLiveControls, immediate ? 0 : 220);
  }

  async function getStatus() {
    while (state.liveControlsUpdating) await sleep(40);
    const raw = await apiGet("/radio/audio/status");
    if (ui.debugRaw.checked) showStatus(JSON.stringify(raw));
    const audio = readAudioStatus(raw);
    if (audio.state === "error") {
      const message = audio.lastError && (audio.lastError.message || audio.lastError.code);
      throw new Error(message || "firmware audio backend reported an error");
    }
    return audio;
  }

  async function holdActiveChannel(generation) {
    state.mode = "auto_lock";
    render();
    let lastActiveAt = Date.now();
    while (generation === state.generation) {
      try {
        let audio = await getStatus();
        if (audio.state === "running" && audio.rms === null) {
          audio = await waitForAudioTelemetry(generation, audio);
        }
        if (audio.state === "running" && audio.rms === null) {
          state.generation += 1;
          state.mode = "idle";
          render(audio);
          showStatus("No PCM telemetry: click Full Scan again, or click a channel again, to enable audio and resume.", true);
          return;
        }
        render(audio);
        if (isSignalPresent(audio)) lastActiveAt = Date.now();
        if (Date.now() - lastActiveAt >= Number(ui.holdSeconds.value) * 1000) return;
      } catch (error) {
        showStatus(`Status error: ${error.message}`, true);
      }
      await sleep(STATUS_POLL_MS);
    }
  }

  async function scan(generation) {
    while (generation === state.generation) {
      state.mode = "scan";
      render();
      try {
        const candidate = await surveyStrongestChannel(generation);
        if (!candidate || generation !== state.generation) return;
        const snrDb = candidate.noiseFloorDbfs === null ? null : candidate.powerDbfs - candidate.noiseFloorDbfs;
        showStatus(`Strongest is channel ${candidate.index + 1} at ${candidate.powerDbfs.toFixed(1)} dBFS${snrDb === null ? "" : ` (${snrDb.toFixed(1)} dB above floor)`}; checking audio.`);
        await tune(candidate.index);
        await sleep(Number(ui.dwellMs.value));
        if (generation !== state.generation) return;
        let audio = await getStatus();
        if (audio.state === "running" && audio.rms === null) {
          audio = await waitForAudioTelemetry(generation, audio);
        }
        if (audio.state === "running" && audio.rms === null) {
          state.generation += 1;
          state.mode = "idle";
          render(audio);
          showStatus("No PCM telemetry: click Full Scan again, or click a channel again, to enable audio and resume.", true);
          return;
        }
        render(audio);
        if (isSignalPresent(audio)) {
          showStatus(`Channel ${state.channelIndex + 1} active; holding until quiet.`);
          await holdActiveChannel(generation);
          if (generation !== state.generation) return;
        } else {
          showStatus(`Channel ${state.channelIndex + 1} did not open squelch; surveying the band again.`);
        }
      } catch (error) {
        showStatus(`Full-band survey: ${error.message}`, true);
        await sleep(500);
      }
    }
  }

  async function startSimulationAudio() {
    state.generation += 1;
    const generation = state.generation;
    state.mode = "simulation";
    render();
    showStatus("Starting synthetic PCM tone. RF and the loopback cable are not used in this mode.");
    try {
      await tune(state.channelIndex);
      if (generation !== state.generation) return;
      const audio = await getStatus();
      render(audio);
      if (audio.backend !== "simulated_pcm") throw new Error("firmware did not select the simulated PCM backend");
      showStatus("Synthetic tone active. Null RMS/squelch fields are expected from this simulator; use the audio player to verify playback.");
    } catch (error) {
      state.mode = "idle";
      render();
      showStatus(`Synthetic audio failed: ${error.message}`, true);
    }
  }

  function startScan() {
    if (ui.simulate.checked) {
      startSimulationAudio();
      return;
    }
    state.generation += 1;
    state.mode = "scan";
    showStatus("Starting full-band strongest-signal scan.");
    render();
    scan(state.generation).catch((error) => {
      stopScan();
      showStatus(`Scanner stopped: ${error.message}`, true);
    });
  }

  function stopScan() {
    state.generation += 1;
    state.mode = "idle";
    render();
    showStatus("Scan paused; receiver remains on the displayed channel.");
  }

  async function holdChannel(index) {
    activateWaitingAudioFromButton();
    state.generation += 1;
    state.mode = "manual_hold";
    state.channelIndex = index;
    render();
    try {
      await tune(index);
      const audio = await getStatus();
      render(audio);
      showStatus(`Holding channel ${index + 1}. Press Full Scan to resume.`);
    } catch (error) {
      showStatus(`Tune failed: ${error.message}`, true);
    }
  }

  async function stopReceiver() {
    state.generation += 1;
    state.mode = "idle";
    if (state.liveControlTimer !== null) clearTimeout(state.liveControlTimer);
    state.liveControlTimer = null;
    state.liveControlNeedsRestart = false;
    try {
      await apiPost("/radio/stop", {});
      state.audioStarted = false;
      state.sessionSignature = "";
      state.lastAudio = null;
      ui.audioPlayer.pause();
      ui.audioPlayer.removeAttribute("src");
      ui.audioPlayer.load();
      showStatus("Receiver stopped and radio released.");
    } catch (error) {
      showStatus(`Could not stop receiver: ${error.message}`, true);
    }
    render();
  }

  async function checkConnection() {
    try {
      const health = await apiGet("/system/health");
      ui.connectionDot.className = "dot up";
      ui.connectionLabel.textContent = "Firmware online";
      showStatus(`Connected${health.version ? ` - firmware ${health.version}` : ""}.`);
    } catch (error) {
      ui.connectionDot.className = "dot down";
      ui.connectionLabel.textContent = "Offline";
      showStatus(`Firmware API unavailable: ${error.message}`, true);
    }
  }

  function saveSettings() {
    const settings = {
      apiBase: ui.apiBase.value, translationHz: ui.translationHz.value,
      squelch: ui.squelch.value, holdSeconds: ui.holdSeconds.value,
      dwellMs: ui.dwellMs.value, gainDb: ui.gainDb.value,
      outputGain: ui.outputGain.value,
      debugRaw: ui.debugRaw.checked
    };
    try { localStorage.setItem(SETTINGS_KEY, JSON.stringify(settings)); } catch (_) {}
  }

  function loadSettings() {
    try {
      const saved = JSON.parse(localStorage.getItem(SETTINGS_KEY) || "null");
      if (!saved) return;
      ["apiBase", "translationHz", "squelch", "holdSeconds", "dwellMs", "gainDb", "outputGain"].forEach((key) => {
        if (saved[key] !== undefined) ui[key].value = saved[key];
      });
      ui.debugRaw.checked = Boolean(saved.debugRaw);
    } catch (_) {}
  }

  function updateControlLabels() {
    ui.squelchValue.textContent = `${ui.squelch.value} dBFS`;
    ui.holdValue.textContent = `${Number(ui.holdSeconds.value).toFixed(1)} s`;
    ui.dwellValue.textContent = `${ui.dwellMs.value} ms`;
    ui.gainValue.textContent = `${ui.gainDb.value} dB`;
    ui.outputGainValue.textContent = Number(ui.outputGain.value) === FIRMWARE_BASE_OUTPUT_GAIN
      ? `${FIRMWARE_BASE_OUTPUT_GAIN.toFixed(1)}x firmware`
      : `${Number(ui.outputGain.value).toFixed(1)}x`;
    applyBrowserSquelch();
    render();
    saveSettings();
  }

  for (let i = 0; i < 14; i += 1) {
    const bar = document.createElement("i");
    bar.style.height = `${4 + Math.round((i * 10) / 13)}px`;
    ui.signalMeter.appendChild(bar);
  }
  CB_CHANNELS_HZ.forEach((frequency, index) => {
    const button = document.createElement("button");
    button.type = "button";
    button.className = "channel-button";
    if (index === 8 || index === 18) button.classList.add("priority");
    button.textContent = String(index + 1);
    button.title = `Channel ${index + 1} - ${(frequency / 1e6).toFixed(3)} MHz`;
    button.setAttribute("aria-label", button.title);
    button.addEventListener("click", () => holdChannel(index));
    state.buttons.push(button);
    ui.channelGrid.appendChild(button);
  });

  loadSettings();
  [ui.squelch, ui.holdSeconds, ui.dwellMs, ui.gainDb, ui.outputGain, ui.translationHz, ui.apiBase, ui.debugRaw].forEach((input) => {
    input.addEventListener("input", updateControlLabels);
    input.addEventListener("change", updateControlLabels);
  });
  ui.gainDb.addEventListener("input", () => queueLiveControlUpdate(false));
  ui.gainDb.addEventListener("change", () => queueLiveControlUpdate(false, true));
  [ui.outputGain].forEach((input) => {
    input.addEventListener("input", () => queueLiveControlUpdate(true));
    input.addEventListener("change", () => queueLiveControlUpdate(true, true));
  });
  ui.scanButton.addEventListener("click", () => {
    if (state.mode === "simulation") stopReceiver();
    else if (["scan", "auto_lock"].includes(state.mode)) stopScan();
    else {
      activateWaitingAudioFromButton();
      startScan();
    }
  });
  ui.stopReceiverButton.addEventListener("click", stopReceiver);
  ui.checkConnection.addEventListener("click", checkConnection);
  ui.simulate.addEventListener("change", async () => {
    saveSettings();
    if (state.audioStarted || state.mode === "simulation") {
      await stopReceiver();
    }
    if (ui.simulate.checked) {
      showStatus("Synthetic audio selected. Press Full Scan to hold the current channel and start the test tone; RF is not used.");
    } else {
      showStatus("Live RF selected. Synthetic audio has been stopped and the player buffer cleared.");
    }
  });
  ui.settingsButton.addEventListener("click", () => {
    const open = ui.settingsPanel.hidden;
    ui.settingsPanel.hidden = !open;
    ui.settingsButton.setAttribute("aria-expanded", String(open));
  });
  document.addEventListener("click", (event) => {
    if (ui.settingsPanel.hidden || ui.settingsPanel.contains(event.target) || ui.settingsButton.contains(event.target)) return;
    ui.settingsPanel.hidden = true;
    ui.settingsButton.setAttribute("aria-expanded", "false");
  });
  window.addEventListener("pagehide", saveSettings);

  updateControlLabels();
  checkConnection();
})();
