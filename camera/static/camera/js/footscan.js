(() => {
  "use strict";

  const cfg = window.FOOTSCAN;
  const $ = (id) => document.getElementById(id);
  const SLOTS = ["on", "off"];
  const LABEL = { on: "LED on", off: "LED off" };
  const VERDICT_COLOR = { high: "#d97706", normal: "#12a150", flat: "#d92d20" };

  const photos = { on: null, off: null };
  const photoUrls = { on: null, off: null };
  let liveOn = false;
  let busy = false;
  let flip = false;
  let cameraSettings = null;

  const live = $("live");
  const still = $("still");
  const previewEmpty = $("preview-empty");
  const previewBadge = $("preview-badge");
  const statusLine = $("status");
  const errorBox = $("error");
  const analyzeButton = $("analyze");
  const clearButton = $("clear");
  const ageInput = $("age");

  // ------------------------------------------------------------------ helpers
  function csrfToken() {
    const match = document.cookie.match(/(?:^|;\s*)csrftoken=([^;]+)/);
    return match ? decodeURIComponent(match[1]) : "";
  }

  async function errorMessage(response) {
    try {
      const data = await response.json();
      if (data && data.error) return data.error;
    } catch (ignored) { /* not JSON */ }
    return `The Raspberry Pi returned HTTP ${response.status}.`;
  }

  async function post(url, body) {
    const isForm = body instanceof FormData;
    const response = await fetch(url, {
      method: "POST",
      headers: isForm
        ? { "X-CSRFToken": csrfToken() }
        : { "X-CSRFToken": csrfToken(), "Content-Type": "application/json" },
      body: isForm ? body : JSON.stringify(body || {}),
      credentials: "same-origin",
    });
    if (!response.ok) throw new Error(await errorMessage(response));
    return response;
  }

  function setStatus(text) {
    statusLine.textContent = text;
  }

  function showError(text) {
    errorBox.textContent = text;
    errorBox.hidden = !text;
  }

  // ------------------------------------------------------------------ camera status pill
  async function refreshStatus() {
    const pill = $("cam-pill");
    const text = $("cam-pill-text");
    try {
      const response = await fetch(cfg.statusUrl, { cache: "no-store" });
      if (!response.ok) throw new Error();
      const status = await response.json();
      cameraSettings = status.settings;
      if (status.ok) {
        pill.dataset.state = "ok";
        text.textContent = `Camera ready · ${status.width}×${status.height}`;
      } else {
        pill.dataset.state = "error";
        text.textContent = status.error || "Camera not ready";
      }
    } catch (error) {
      pill.dataset.state = "error";
      text.textContent = "Pi not reachable";
    }
  }

  // ------------------------------------------------------------------ live view
  function updatePreview() {
    live.hidden = !liveOn;
    previewBadge.hidden = !liveOn;
    still.hidden = liveOn || !still.getAttribute("src");
    previewEmpty.hidden = liveOn || !still.hidden;
    $("live-toggle").textContent = liveOn ? "Stop live view" : "Start live view";
  }

  function startLive(message) {
    if (liveOn) {
      if (message) setStatus(message);
      return;
    }
    liveOn = true;
    live.onerror = () => {
      if (!liveOn) return;
      stopLive();
      setStatus("The live view could not be loaded. Check that the camera is connected to the Raspberry Pi.");
    };
    live.src = `${cfg.streamUrl}?t=${Date.now()}`;
    updatePreview();
    setStatus(message || "Live view on. Place the foot on the glass, switch the LED on, then capture.");
  }

  function stopLive() {
    liveOn = false;
    live.onerror = null;
    live.removeAttribute("src"); // closes the MJPEG connection
    updatePreview();
  }

  $("live-toggle").addEventListener("click", () => {
    if (liveOn) {
      stopLive();
      setStatus("Live view stopped.");
    } else {
      startLive();
    }
  });

  // ------------------------------------------------------------------ orientation
  document.querySelectorAll("[data-orient]").forEach((button) => {
    button.addEventListener("click", async () => {
      const key = button.dataset.orient;
      const current = cameraSettings || { rotate: 0, flip_h: false, flip_v: false };
      const patch = key === "rotate"
        ? { rotate: ((current.rotate || 0) + 90) % 360 }
        : { [key]: !current[key] };
      document.querySelectorAll("[data-orient]").forEach((b) => { b.disabled = true; });
      try {
        const status = await (await post(cfg.settingsUrl, patch)).json();
        cameraSettings = status.settings;
        const s = status.settings;
        setStatus(`Orientation: rotated ${s.rotate}°` + (s.flip_h ? ", mirrored" : "") + (s.flip_v ? ", flipped" : "")
          + (liveOn ? "." : ". Start the live view to see it."));
      } catch (error) {
        setStatus(error.message);
      } finally {
        document.querySelectorAll("[data-orient]").forEach((b) => { b.disabled = false; });
      }
    });
  });

  // ------------------------------------------------------------------ photo slots
  function slotElement(slot) {
    return document.querySelector(`[data-slot="${slot}"]`);
  }

  function setPhoto(slot, blob) {
    if (photoUrls[slot]) URL.revokeObjectURL(photoUrls[slot]);
    photos[slot] = blob;
    photoUrls[slot] = blob ? URL.createObjectURL(blob) : null;
    const image = slotElement(slot).querySelector("img");
    const empty = slotElement(slot).querySelector(".slot-empty");
    if (blob) {
      image.src = photoUrls[slot];
      image.hidden = false;
      empty.hidden = true;
    } else {
      image.removeAttribute("src");
      image.hidden = true;
      empty.hidden = false;
      slotElement(slot).querySelector("input").value = "";
    }
    flip = false;
    updateButtons();
  }

  function updateButtons() {
    SLOTS.forEach((slot) => {
      const button = document.querySelector(`[data-capture="${slot}"]`);
      button.textContent = `${photos[slot] ? "Recapture" : "Capture"} ${LABEL[slot]}`;
      button.classList.toggle("btn-primary", slot === "on" && !photos.on);
      button.disabled = busy;
    });
    analyzeButton.disabled = busy || !photos.on;
    clearButton.hidden = !(photos.on || photos.off);
  }

  function showStill(blob) {
    if (still.src.startsWith("blob:")) URL.revokeObjectURL(still.src);
    still.src = URL.createObjectURL(blob);
    updatePreview();
  }

  async function capture(slot) {
    busy = true;
    updateButtons();
    showError("");
    setStatus(`Capturing the ${LABEL[slot]} photo…`);
    try {
      const response = await post(cfg.captureUrl, { frames: cfg.captureFrames });
      const blob = await response.blob();
      setPhoto(slot, new File([blob], `foot-led-${slot}.jpg`, { type: "image/jpeg" }));
      showStill(blob);
      setStatus(slot === "on"
        ? "LED-on photo captured. Select Analyse footprint, or also capture LED off (backup) without moving the foot."
        : "LED-off photo captured. It is only used when the LED colour alone cannot be separated.");
    } catch (error) {
      setStatus(error.message || "Could not capture a photo.");
    } finally {
      busy = false;
      updateButtons();
    }
  }

  document.querySelectorAll("[data-capture]").forEach((button) => {
    button.addEventListener("click", () => capture(button.dataset.capture));
  });

  document.querySelectorAll("[data-file]").forEach((input) => {
    const slot = input.dataset.file;
    input.addEventListener("change", () => {
      if (input.files && input.files[0]) setPhoto(slot, input.files[0]);
    });
    const drop = input.closest(".slot-drop");
    drop.addEventListener("dragover", (event) => {
      event.preventDefault();
      drop.classList.add("dragging");
    });
    drop.addEventListener("dragleave", () => drop.classList.remove("dragging"));
    drop.addEventListener("drop", (event) => {
      event.preventDefault();
      drop.classList.remove("dragging");
      const file = event.dataTransfer.files && event.dataTransfer.files[0];
      if (file) setPhoto(slot, file);
    });
  });

  clearButton.addEventListener("click", () => {
    SLOTS.forEach((slot) => setPhoto(slot, null));
    showError("");
    setStatus("Photos cleared. Switch the LED on, then capture LED on.");
  });

  // ------------------------------------------------------------------ analysis
  function readAge() {
    const age = Number(ageInput.value);
    if (!Number.isInteger(age) || age < Number(ageInput.min) || age > Number(ageInput.max)) {
      throw new Error(`Enter an age between ${ageInput.min} and ${ageInput.max} years.`);
    }
    return age;
  }

  async function analyze() {
    showError("");
    let age;
    try {
      age = readAge();
    } catch (error) {
      showError(error.message);
      ageInput.focus();
      return;
    }
    busy = true;
    updateButtons();
    analyzeButton.classList.add("is-loading");
    try {
      const form = new FormData();
      form.append("photo_on", photos.on, photos.on.name || "led-on.jpg");
      if (photos.off) form.append("photo_off", photos.off, photos.off.name || "led-off.jpg");
      form.append("age", String(age));
      form.append("flip", flip ? "1" : "0");
      const result = await (await post(cfg.analyzeUrl, form)).json();
      renderResult(result);
    } catch (error) {
      showError(error.message || "The analysis failed. Try capturing the photo again.");
    } finally {
      busy = false;
      analyzeButton.classList.remove("is-loading");
      updateButtons();
    }
  }

  analyzeButton.addEventListener("click", analyze);
  ageInput.addEventListener("keydown", (event) => {
    if (event.key === "Enter" && !analyzeButton.disabled) analyze();
  });

  function renderResult(result) {
    $("result-age").textContent = `Age ${result.age}`;
    // The Pi puts the photos the right way round when they were in the wrong slots.
    const litUrl = result.swapped ? photoUrls.off : photoUrls.on;
    const unlitUrl = result.swapped ? photoUrls.on : photoUrls.off;
    $("result-on").src = litUrl;
    $("result-off-panel").hidden = !unlitUrl;
    if (unlitUrl) $("result-off").src = unlitUrl;
    const swatch = $("result-led");
    swatch.hidden = !result.led_color;
    if (result.led_color) swatch.style.background = result.led_color;
    $("result-mode-text").textContent = (result.mode === "pair"
      ? "Footprint = pixels lit by the LED (LED on − LED off): the LED colour alone could not be separated."
      : "Footprint = LED-coloured area of the LED-on photo (LED colour found automatically).")
      + (result.swapped ? " The two photos were in the wrong slots and were swapped automatically." : "");
    $("result-footprint").src = result.images.footprint;
    $("result-overlay").src = result.images.overlay;
    $("result-ai").textContent = result.arch_index.toFixed(3);

    const verdictBox = $("result-verdict");
    if (result.verdict) {
      $("result-verdict-text").textContent = result.verdict.label;
      verdictBox.style.setProperty("--verdict", VERDICT_COLOR[result.verdict.code] || "#78827d");
      $("result-range").textContent =
        `Normal range for age ${result.age}: ${result.verdict.normal_low.toFixed(3)} – ${result.verdict.normal_high.toFixed(3)}`;
    } else {
      $("result-verdict-text").textContent = "No reference for this age";
      verdictBox.style.setProperty("--verdict", "#78827d");
      $("result-range").textContent = "Age references start at 4 years.";
    }
    $("result-comment").textContent = result.verdict ? result.verdict.comment : "";
    $("result-comment").hidden = !result.verdict;
    $("result-length").textContent =
      `Foot length L = K → J = ${result.length_px.toFixed(0)} px, split into 3 equal parts of ` +
      `${result.third_px.toFixed(0)} px: A (heel), B (midfoot), C (forefoot).`;

    const bar = $("zone-bar");
    const list = $("zones");
    bar.replaceChildren();
    list.replaceChildren();
    result.zones.forEach((zone, index) => {
      const part = document.createElement("span");
      part.style.width = `${zone.percent}%`;
      part.style.background = zone.color;
      bar.appendChild(part);

      const row = document.createElement("div");
      row.className = "zone";
      const name = document.createElement("span");
      const dot = document.createElement("i");
      dot.style.background = zone.color;
      name.append(dot, `${"ABC"[index]} · ${zone.name}`);
      const value = document.createElement("strong");
      value.textContent = `${zone.percent}%`;
      row.append(name, value);
      list.appendChild(row);
    });

    $("result-toes").textContent = result.toes_excluded
      ? "Only the sole is measured: the toes (grey) are cut off at the gap between the ball of the foot and the toes."
      : "No toes were detected, so the whole footprint is measured.";
    $("result-edge").hidden = !result.touches_edge;

    const section = $("result");
    section.hidden = false;
    section.scrollIntoView({ behavior: "smooth", block: "start" });
  }

  $("swap-axis").addEventListener("click", () => {
    if (!photos.on || busy) return;
    flip = !flip;
    analyze();
  });

  function backToCamera(message) {
    $("capture").scrollIntoView({ behavior: "smooth", block: "start" });
    startLive(message);
  }

  $("retake-all").addEventListener("click", () => {
    SLOTS.forEach((slot) => setPhoto(slot, null));
    $("result").hidden = true;
    backToCamera("Retaking the photos. Switch the LED on, then capture LED on.");
  });

  // ------------------------------------------------------------------ start
  updateButtons();
  updatePreview();
  refreshStatus();
  setInterval(() => {
    if (!document.hidden) refreshStatus();
  }, 5000);
})();
