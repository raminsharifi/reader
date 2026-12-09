const DEFAULT_SETTINGS = {
  backendUrl: "http://127.0.0.1:8765",
  firecrawlApiKey: "",
  voice: "Easton",
  customVoice: "",
  speed: 1.0,
  includeImages: true,
  pickerMode: "from-here"
};

const state = {
  settings: { ...DEFAULT_SETTINGS },
  backendHealthy: false,
  firecrawlConfiguredOnServer: false,
  isPicking: false,
  activeTabId: null,
  sourceLabel: "",
  rawText: "",
  rawIsMarkdown: false,
  rawBlocks: [],
  detectedImages: [],
  visualSummary: "",
  screenshotOcrText: "",
  chunks: [], // [{ index, text, blockId }]
  currentIndex: -1,
  isPlaying: false,
  isPaused: false,
  isSynthesizing: false,
  playbackSessionId: 0
};

const audioEl = new Audio();
audioEl.preload = "auto";

// Maps `${chunkIndex}|${voice}|${speedKey}` -> { url: string | null, promise: Promise<string> | null, controller: AbortController | null }
const audioCache = new Map();

const els = {
  refreshHealthBtn: document.getElementById("refresh-health-btn"),
  backendStatusPill: document.getElementById("backend-status-pill"),
  backendStatusText: document.getElementById("backend-status-text"),
  offlineStatusPill: document.getElementById("offline-status-pill"),
  offlineStatusText: document.getElementById("offline-status-text"),
  firecrawlStatusPill: document.getElementById("firecrawl-status-pill"),
  firecrawlStatusText: document.getElementById("firecrawl-status-text"),

  modeFromHereBtn: document.getElementById("mode-from-here"),
  modeBlockOnlyBtn: document.getElementById("mode-block-only"),
  pickStartBtn: document.getElementById("pick-start-btn"),
  pickStartLabel: document.getElementById("pick-start-label"),
  readSelectionBtn: document.getElementById("read-selection-btn"),
  ocrTabBtn: document.getElementById("ocr-tab-btn"),
  scanFirecrawlBtn: document.getElementById("scan-firecrawl-btn"),
  feedbackBanner: document.getElementById("feedback-banner"),

  imageCountBadge: document.getElementById("image-count-badge"),
  includeImagesToggle: document.getElementById("include-images-toggle"),
  visualSummaryBox: document.getElementById("visual-summary-box"),
  imagesEmptyState: document.getElementById("images-empty-state"),
  imagesList: document.getElementById("images-list"),

  sourceMeta: document.getElementById("source-meta"),
  playbackStatePill: document.getElementById("playback-state-pill"),
  prevBtn: document.getElementById("prev-btn"),
  playPauseBtn: document.getElementById("play-pause-btn"),
  playIcon: document.getElementById("play-icon"),
  pauseIcon: document.getElementById("pause-icon"),
  playPauseLabel: document.getElementById("play-pause-label"),
  stopBtn: document.getElementById("stop-btn"),
  nextBtn: document.getElementById("next-btn"),

  voiceSelect: document.getElementById("voice-select"),
  customVoiceRow: document.getElementById("custom-voice-row"),
  customVoiceInput: document.getElementById("custom-voice-input"),
  speedSlider: document.getElementById("speed-slider"),
  speedValue: document.getElementById("speed-value"),

  chunkProgress: document.getElementById("chunk-progress"),
  queueEmptyState: document.getElementById("queue-empty-state"),
  chunkList: document.getElementById("chunk-list"),

  settingsForm: document.getElementById("settings-form"),
  backendUrlInput: document.getElementById("backend-url-input"),
  firecrawlKeyInput: document.getElementById("firecrawl-key-input"),
  toggleKeyVisibility: document.getElementById("toggle-key-visibility"),
  settingsStatus: document.getElementById("settings-status")
};

function getBackendBaseUrl() {
  const raw = (state.settings.backendUrl || DEFAULT_SETTINGS.backendUrl).trim();
  return raw.replace(/\/+$/, "");
}

function getEffectiveVoice() {
  if (els.voiceSelect.value === "__custom__") {
    const custom = els.customVoiceInput.value.trim();
    return custom || "Easton";
  }
  return els.voiceSelect.value || "Easton";
}

function getEffectiveSpeed() {
  const parsed = Number.parseFloat(els.speedSlider.value);
  if (!Number.isFinite(parsed)) {
    return 1.0;
  }
  return Math.max(0.75, Math.min(1.5, Math.round(parsed * 100) / 100));
}

function setBanner(message, tone = "info") {
  if (!message) {
    els.feedbackBanner.classList.add("hidden");
    els.feedbackBanner.textContent = "";
    return;
  }
  els.feedbackBanner.textContent = message;
  els.feedbackBanner.className = `feedback-banner ${tone}`;
}

function setPlaybackPill(label, tone = "neutral") {
  els.playbackStatePill.textContent = label;
  els.playbackStatePill.className = `pill pill-${tone}`;
}

function updatePickerModeUi() {
  const isFromHere = state.settings.pickerMode !== "block-only";
  els.modeFromHereBtn.classList.toggle("active", isFromHere);
  els.modeFromHereBtn.setAttribute("aria-pressed", String(isFromHere));
  els.modeBlockOnlyBtn.classList.toggle("active", !isFromHere);
  els.modeBlockOnlyBtn.setAttribute("aria-pressed", String(!isFromHere));
}

function updatePickingUi() {
  els.pickStartBtn.classList.toggle("is-picking", state.isPicking);
  els.pickStartLabel.textContent = state.isPicking
    ? "Cancel Picker (Esc on page)"
    : "Pick Start Point on Page";
}

function updateTransportUi() {
  const hasChunks = state.chunks.length > 0;
  els.playPauseBtn.disabled = !hasChunks;
  els.stopBtn.disabled = !hasChunks && !state.isPlaying && !state.isPaused;
  els.prevBtn.disabled = !hasChunks || state.currentIndex <= 0;
  els.nextBtn.disabled = !hasChunks || state.currentIndex >= state.chunks.length - 1;

  const showPause = state.isPlaying && !state.isPaused;
  els.playIcon.classList.toggle("hidden", showPause);
  els.pauseIcon.classList.toggle("hidden", !showPause);
  els.playPauseLabel.textContent = showPause ? "Pause" : state.isPaused ? "Resume" : "Play";

  const displayIndex = hasChunks && state.currentIndex >= 0 ? state.currentIndex + 1 : 0;
  els.chunkProgress.textContent = `${displayIndex} / ${state.chunks.length}`;
}

function clearAudioCache() {
  for (const entry of audioCache.values()) {
    if (entry.controller) {
      entry.controller.abort();
    }
    if (entry.url) {
      URL.revokeObjectURL(entry.url);
    }
  }
  audioCache.clear();
}

async function saveSettings(partial) {
  state.settings = { ...state.settings, ...partial };
  await chrome.storage.local.set({ browserReaderSettings: state.settings });
}

async function loadSettings() {
  const stored = await chrome.storage.local.get("browserReaderSettings");
  if (stored && stored.browserReaderSettings) {
    state.settings = { ...DEFAULT_SETTINGS, ...stored.browserReaderSettings };
  }
  els.backendUrlInput.value = state.settings.backendUrl;
  els.firecrawlKeyInput.value = state.settings.firecrawlApiKey || "";
  els.includeImagesToggle.checked = Boolean(state.settings.includeImages);
  els.speedSlider.value = String(state.settings.speed || 1.0);
  els.speedValue.textContent = `${Number(state.settings.speed || 1.0).toFixed(2)}x`;
  els.customVoiceInput.value = state.settings.customVoice || "";
  updatePickerModeUi();
}

function updateFirecrawlPill() {
  const hasLocalKey = Boolean((state.settings.firecrawlApiKey || "").trim());
  if (!state.backendHealthy) {
    els.firecrawlStatusPill.className = "pill pill-neutral";
    els.firecrawlStatusText.textContent = hasLocalKey
      ? "Firecrawl: Key saved"
      : "Firecrawl: --";
    return;
  }

  if (state.firecrawlConfiguredOnServer || hasLocalKey) {
    els.firecrawlStatusPill.className = "pill pill-ok";
    els.firecrawlStatusText.textContent = hasLocalKey
      ? "Firecrawl: Key set"
      : "Firecrawl: Ready";
  } else {
    els.firecrawlStatusPill.className = "pill pill-warn";
    els.firecrawlStatusText.textContent = "Firecrawl: Needs key";
  }
}

function updateOfflineStatusPill(healthData) {
  if (!healthData) {
    els.offlineStatusPill.className = "pill pill-neutral";
    els.offlineStatusText.textContent = "Local Model: --";
    els.offlineStatusPill.title = "Start the local backend to inspect offline model status.";
    return;
  }

  const offlineMode = Boolean(healthData.offline_mode);
  const localReady = Boolean(healthData.local_weights_ready || healthData.model_loaded);
  const pttsInstalled = Boolean(healthData.ptts_installed);
  const ocrEngines = Array.isArray(healthData.ocr_engines) ? healthData.ocr_engines : [];
  const hasVision = ocrEngines.includes("macos_vision");

  const tooltipParts = [
    `Model: ${healthData.model || "gradium/phonon-31m-en"}`,
    `Offline mode: ${offlineMode ? "enabled" : "disabled"}`,
    `Local weights ready: ${localReady ? "yes" : "no"}`,
    `Local OCR: ${ocrEngines.length > 0 ? ocrEngines.join(", ") : "none"}`
  ];
  els.offlineStatusPill.title = tooltipParts.join(" | ");

  if (localReady && offlineMode) {
    els.offlineStatusPill.className = "pill pill-ok";
    els.offlineStatusText.textContent = hasVision
      ? "Offline Ready \u2022 Local Mac Model"
      : "Offline Ready (Local Model)";
  } else if (localReady) {
    els.offlineStatusPill.className = "pill pill-ok";
    els.offlineStatusText.textContent = "Local Mac Model Ready";
  } else if (offlineMode) {
    els.offlineStatusPill.className = "pill pill-warn";
    els.offlineStatusText.textContent = "Offline Mode (Prefetch Weights)";
  } else if (pttsInstalled) {
    els.offlineStatusPill.className = "pill pill-info";
    els.offlineStatusText.textContent = "Local Mac Model (Not Prefetched)";
  } else {
    els.offlineStatusPill.className = "pill pill-warn";
    els.offlineStatusText.textContent = "Local Model: ptts Missing";
  }
}

async function checkBackendHealth() {
  els.backendStatusPill.className = "pill pill-neutral";
  els.backendStatusText.textContent = "Checking backend...";
  updateOfflineStatusPill(null);

  try {
    const response = await fetch(`${getBackendBaseUrl()}/api/health`, {
      method: "GET"
    });
    if (!response.ok) {
      throw new Error(`HTTP ${response.status}`);
    }
    const data = await response.json();
    state.backendHealthy = true;
    state.firecrawlConfiguredOnServer = Boolean(data.firecrawl_configured);

    els.backendStatusPill.className = "pill pill-ok";
    els.backendStatusText.textContent = "Backend Online";
    updateOfflineStatusPill(data);
    updateFirecrawlPill();
    await loadVoices();
    return true;
  } catch (_err) {
    state.backendHealthy = false;
    state.firecrawlConfiguredOnServer = false;
    els.backendStatusPill.className = "pill pill-error";
    els.backendStatusText.textContent = "Backend Offline";
    updateOfflineStatusPill(null);
    updateFirecrawlPill();
    return false;
  }
}

async function loadVoices() {
  try {
    const response = await fetch(`${getBackendBaseUrl()}/api/voices`, {
      method: "GET"
    });
    if (!response.ok) {
      return;
    }
    const data = await response.json();
    const rawVoices = Array.isArray(data.voices) ? data.voices : [];
    const defaultVoice = data.default_voice || data.default || "Easton";

    const normalized = [];
    const seen = new Set();
    for (const item of rawVoices) {
      const id = typeof item === "string" ? item : item?.id || item?.name;
      const label = typeof item === "string" ? item : item?.label || item?.name || item?.id;
      if (id && !seen.has(id)) {
        seen.add(id);
        normalized.push({ id, label });
      }
    }
    if (!seen.has("Easton")) {
      normalized.unshift({ id: "Easton", label: "Easton" });
    }

    const desiredVoice = state.settings.voice || defaultVoice;
    els.voiceSelect.textContent = "";
    for (const v of normalized) {
      const opt = document.createElement("option");
      opt.value = v.id;
      opt.textContent = v.label;
      els.voiceSelect.appendChild(opt);
    }
    const customOpt = document.createElement("option");
    customOpt.value = "__custom__";
    customOpt.textContent = "Custom voice...";
    els.voiceSelect.appendChild(customOpt);

    if (desiredVoice === "__custom__" || !normalized.some((v) => v.id === desiredVoice)) {
      if (desiredVoice && desiredVoice !== "__custom__") {
        els.customVoiceInput.value = desiredVoice;
      }
      els.voiceSelect.value = "__custom__";
      els.customVoiceRow.classList.remove("hidden");
    } else {
      els.voiceSelect.value = desiredVoice;
      els.customVoiceRow.classList.add("hidden");
    }
  } catch (_err) {
    // Keep default Easton option if voice fetch fails
  }
}

async function getActiveTab() {
  const tabs = await chrome.tabs.query({ active: true, currentWindow: true });
  return tabs[0] || null;
}

async function sendToActiveTab(payload, tabId = null) {
  return await chrome.runtime.sendMessage({
    type: "FORWARD_TO_TAB",
    tabId,
    payload
  });
}

function buildImageDescriptionSummary(images) {
  if (!Array.isArray(images) || images.length === 0) {
    return "";
  }
  const lines = [];
  images.forEach((img, idx) => {
    const desc = (img.ocr_text || img.description || img.alt || "").trim();
    if (desc) {
      lines.push(`Image ${idx + 1}: ${desc}`);
    }
  });
  return lines.join("\n");
}

function renderImageInsights() {
  const images = state.detectedImages || [];
  const count = images.length;
  els.imageCountBadge.textContent = count === 1 ? "1 image" : `${count} images`;
  els.imageCountBadge.classList.toggle("has-items", count > 0);

  if (state.visualSummary) {
    els.visualSummaryBox.textContent = state.visualSummary;
    els.visualSummaryBox.classList.remove("hidden");
  } else {
    els.visualSummaryBox.classList.add("hidden");
    els.visualSummaryBox.textContent = "";
  }

  els.imagesList.textContent = "";
  if (count === 0) {
    els.imagesEmptyState.classList.remove("hidden");
    els.imagesList.classList.add("hidden");
    return;
  }

  els.imagesEmptyState.classList.add("hidden");
  els.imagesList.classList.remove("hidden");

  images.forEach((img, idx) => {
    const li = document.createElement("li");
    li.className = "image-item";

    const top = document.createElement("div");
    top.className = "image-item-top";

    const title = document.createElement("strong");
    title.textContent = `Image ${idx + 1}`;
    top.appendChild(title);

    const descText = (img.ocr_text || img.alt || img.description || "").trim();
    const tag = document.createElement("span");
    if (img.ocr_text) {
      tag.className = "image-tag";
      tag.textContent = "OCR text";
    } else if (img.alt_quality === "missing" || (!img.alt && !img.description)) {
      tag.className = "image-tag missing-alt";
      tag.textContent = "Missing alt";
    } else if (img.alt_quality === "generic") {
      tag.className = "image-tag missing-alt";
      tag.textContent = "Generic alt";
    } else {
      tag.className = "image-tag";
      tag.textContent = "Alt text";
    }
    top.appendChild(tag);

    const desc = document.createElement("div");
    desc.className = "image-desc";
    desc.textContent = descText || "No alt text or OCR description available.";

    li.appendChild(top);
    li.appendChild(desc);

    const src = img.src || img.url || "";
    if (src) {
      const srcEl = document.createElement("div");
      srcEl.className = "image-src";
      srcEl.title = src;
      srcEl.textContent = src;
      li.appendChild(srcEl);
    }

    els.imagesList.appendChild(li);
  });
}

function mapChunksToBlocks(chunks, blocks) {
  if (!Array.isArray(blocks) || blocks.length === 0) {
    return chunks.map((chunk, i) => ({
      index: typeof chunk.index === "number" ? chunk.index : i,
      text: typeof chunk === "string" ? chunk : chunk.text || "",
      blockId: null
    }));
  }

  const normalizedBlocks = blocks.map((b) => ({
    id: b.id,
    norm: (b.text || "").toLowerCase().replace(/\s+/g, " ").trim()
  }));

  let searchCursor = 0;
  return chunks.map((chunk, i) => {
    const text = typeof chunk === "string" ? chunk : chunk.text || "";
    const snippet = text.toLowerCase().replace(/\s+/g, " ").trim().slice(0, 36);
    let matchedBlockId = null;

    if (snippet.length >= 6) {
      for (let bIdx = searchCursor; bIdx < normalizedBlocks.length; bIdx += 1) {
        if (normalizedBlocks[bIdx].norm.includes(snippet)) {
          matchedBlockId = normalizedBlocks[bIdx].id;
          searchCursor = bIdx;
          break;
        }
      }
      if (!matchedBlockId) {
        for (let bIdx = 0; bIdx < normalizedBlocks.length; bIdx += 1) {
          if (normalizedBlocks[bIdx].norm.includes(snippet)) {
            matchedBlockId = normalizedBlocks[bIdx].id;
            break;
          }
        }
      }
    }

    return {
      index: typeof chunk.index === "number" ? chunk.index : i,
      text,
      blockId: matchedBlockId
    };
  });
}

function fallbackClientChunk(text, maxChars = 280) {
  const cleaned = (text || "").replace(/\s+/g, " ").trim();
  if (!cleaned) {
    return [];
  }
  const sentences = cleaned.match(/[^.!?]+[.!?]+|[^.!?]+$/g) || [cleaned];
  const out = [];
  let buffer = "";

  for (const rawSentence of sentences) {
    const sentence = rawSentence.trim();
    if (!sentence) {
      continue;
    }
    if (buffer && buffer.length + 1 + sentence.length > maxChars) {
      out.push({ index: out.length, text: buffer });
      buffer = sentence;
    } else {
      buffer = buffer ? `${buffer} ${sentence}` : sentence;
    }
    while (buffer.length > maxChars) {
      let splitAt = buffer.lastIndexOf(" ", maxChars);
      if (splitAt < 80) {
        splitAt = maxChars;
      }
      out.push({ index: out.length, text: buffer.slice(0, splitAt).trim() });
      buffer = buffer.slice(splitAt).trim();
    }
  }
  if (buffer) {
    out.push({ index: out.length, text: buffer });
  }
  return out;
}

function renderChunkList() {
  els.chunkList.textContent = "";
  if (state.chunks.length === 0) {
    els.queueEmptyState.classList.remove("hidden");
    els.chunkList.classList.add("hidden");
    updateTransportUi();
    return;
  }

  els.queueEmptyState.classList.add("hidden");
  els.chunkList.classList.remove("hidden");

  const voice = getEffectiveVoice();
  const speedKey = getEffectiveSpeed().toFixed(2);

  state.chunks.forEach((chunk, idx) => {
    const li = document.createElement("li");
    li.className = "chunk-item";
    li.dataset.index = String(idx);
    if (idx === state.currentIndex) {
      li.classList.add("active");
    }

    const num = document.createElement("span");
    num.className = "chunk-index";
    num.textContent = `#${idx + 1}`;

    const body = document.createElement("span");
    body.className = "chunk-text";
    body.textContent = chunk.text;

    li.appendChild(num);
    li.appendChild(body);

    const cacheKey = `${idx}|${voice}|${speedKey}`;
    if (idx === state.currentIndex && state.isSynthesizing) {
      const badge = document.createElement("span");
      badge.className = "chunk-badge";
      badge.textContent = "TTS...";
      li.appendChild(badge);
    } else if (idx === state.currentIndex && state.isPlaying && !state.isPaused) {
      const badge = document.createElement("span");
      badge.className = "chunk-badge";
      badge.textContent = "Playing";
      li.appendChild(badge);
    } else if (audioCache.has(cacheKey) && audioCache.get(cacheKey).url) {
      const badge = document.createElement("span");
      badge.className = "chunk-badge";
      badge.textContent = "Ready";
      li.appendChild(badge);
    }

    li.addEventListener("click", () => {
      jumpToChunk(idx);
    });

    els.chunkList.appendChild(li);
  });

  if (state.currentIndex >= 0) {
    const activeEl = els.chunkList.querySelector(`.chunk-item[data-index="${state.currentIndex}"]`);
    if (activeEl) {
      activeEl.scrollIntoView({ behavior: "smooth", block: "nearest" });
    }
  }

  updateTransportUi();
}

function composeReadingText() {
  const baseText = (state.rawText || "").trim();
  if (!state.settings.includeImages) {
    return baseText;
  }

  const parts = [];
  if (baseText) {
    parts.push(baseText);
  }

  const imageDescriptions = buildImageDescriptionSummary(state.detectedImages);
  if (imageDescriptions) {
    // Avoid duplicating descriptions if already embedded in Firecrawl text
    const lowerBase = baseText.toLowerCase();
    if (!lowerBase.includes("image 1:")) {
      parts.push(`Images in this section.\n${imageDescriptions}`);
    }
  }
  return parts.join("\n\n").trim();
}

async function prepareReadingQueue({ autoPlay = true } = {}) {
  await stopPlayback({ clearHighlight: true });

  const baseText = (state.rawText || "").trim();
  const includeImages = Boolean(state.settings.includeImages);
  const offlineCombined = composeReadingText();

  if (!baseText && (!includeImages || !offlineCombined)) {
    state.chunks = [];
    state.currentIndex = -1;
    els.sourceMeta.textContent = state.sourceLabel
      ? `${state.sourceLabel} \u2022 No readable text found`
      : "No text loaded yet";
    renderChunkList();
    setBanner("No readable text was found in that selection or page.", "warning");
    return;
  }

  setBanner("Preparing speech chunks...", "info");
  let rawChunks = [];

  try {
    const extraDescriptions = [];
    if (includeImages && state.screenshotOcrText) {
      extraDescriptions.push(`Text detected in page screenshot: ${state.screenshotOcrText}`);
    }

    const requestImages =
      !state.rawIsMarkdown && includeImages
        ? state.detectedImages.map((img) => ({
            src: img.src || img.url || null,
            url: img.url || img.src || null,
            alt: img.alt || null,
            ocr_text: img.ocr_text || null,
            description:
              img.alt_quality === "missing" || img.alt_quality === "generic"
                ? null
                : img.description || null
          }))
        : [];

    const response = await fetch(`${getBackendBaseUrl()}/api/prepare-reading`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        text: baseText,
        include_image_descriptions: includeImages,
        image_descriptions: extraDescriptions,
        images: requestImages
      })
    });
    if (!response.ok) {
      throw new Error(`HTTP ${response.status}`);
    }
    const data = await response.json();
    rawChunks = Array.isArray(data.chunks) ? data.chunks : [];
  } catch (_err) {
    rawChunks = fallbackClientChunk(offlineCombined);
    if (!state.backendHealthy) {
      setBanner(
        "Backend is offline. Chunks prepared locally — start the Phonon backend to play audio.",
        "warning"
      );
    }
  }

  state.chunks = mapChunksToBlocks(rawChunks, state.rawBlocks);
  state.currentIndex = state.chunks.length > 0 ? 0 : -1;
  els.sourceMeta.textContent = `${state.sourceLabel || "Page text"} \u2022 ${state.chunks.length} chunk${state.chunks.length === 1 ? "" : "s"}`;
  renderChunkList();

  if (state.chunks.length === 0) {
    setBanner("No speakable text remained after cleaning.", "warning");
    return;
  }

  if (state.backendHealthy) {
    setBanner(`Ready to read ${state.chunks.length} chunk${state.chunks.length === 1 ? "" : "s"}.`, "success");
    if (autoPlay) {
      await playChunk(0);
    }
  }
}

async function fetchChunkAudioUrl(index, sessionId) {
  const chunk = state.chunks[index];
  if (!chunk || !chunk.text) {
    throw new Error("Empty chunk");
  }

  const voice = getEffectiveVoice();
  const speed = getEffectiveSpeed();
  const cacheKey = `${index}|${voice}|${speed.toFixed(2)}`;

  const existing = audioCache.get(cacheKey);
  if (existing) {
    if (existing.url) {
      return existing.url;
    }
    if (existing.promise) {
      return await existing.promise;
    }
  }

  const controller = new AbortController();
  const fetchPromise = (async () => {
    const response = await fetch(`${getBackendBaseUrl()}/api/tts`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      signal: controller.signal,
      body: JSON.stringify({
        text: chunk.text,
        voice,
        speed
      })
    });

    if (!response.ok) {
      let detail = "";
      try {
        detail = await response.text();
      } catch (_err) {
        detail = "";
      }
      throw new Error(`TTS failed (HTTP ${response.status})${detail ? `: ${detail}` : ""}`);
    }

    const blob = await response.blob();
    const url = URL.createObjectURL(blob);

    if (sessionId !== state.playbackSessionId) {
      URL.revokeObjectURL(url);
      throw new Error("Playback session superseded");
    }

    audioCache.set(cacheKey, { url, promise: null, controller: null });
    renderChunkList();
    return url;
  })();

  audioCache.set(cacheKey, { url: null, promise: fetchPromise, controller });

  try {
    return await fetchPromise;
  } catch (error) {
    const current = audioCache.get(cacheKey);
    if (current && current.promise === fetchPromise) {
      audioCache.delete(cacheKey);
    }
    throw error;
  }
}

function prefetchNextChunk(currentIndex, sessionId) {
  const nextIndex = currentIndex + 1;
  if (nextIndex >= state.chunks.length) {
    return;
  }
  (async () => {
    try {
      await fetchChunkAudioUrl(nextIndex, sessionId);
    } catch (_err) {
      // Prefetch errors are non-fatal; playback will retry if user reaches this chunk
    }
  })();
}

async function highlightActiveChunkOnPage(chunk) {
  if (!chunk) {
    return;
  }
  try {
    await sendToActiveTab(
      {
        type: "HIGHLIGHT_CHUNK",
        blockId: chunk.blockId || null,
        text: chunk.text
      },
      state.activeTabId
    );
  } catch (_err) {
    // Tab may have navigated or be non-scriptable
  }
}

async function clearPageHighlight() {
  try {
    await sendToActiveTab({ type: "CLEAR_HIGHLIGHT" }, state.activeTabId);
  } catch (_err) {
    // Ignore if tab closed
  }
}

async function playChunk(index) {
  if (index < 0 || index >= state.chunks.length) {
    await stopPlayback({ clearHighlight: true });
    return;
  }

  state.playbackSessionId += 1;
  const sessionId = state.playbackSessionId;

  audioEl.pause();
  audioEl.removeAttribute("src");

  state.currentIndex = index;
  state.isPlaying = true;
  state.isPaused = false;
  state.isSynthesizing = true;
  setPlaybackPill("Synthesizing...", "info");
  renderChunkList();

  const chunk = state.chunks[index];
  await highlightActiveChunkOnPage(chunk);

  try {
    const audioUrl = await fetchChunkAudioUrl(index, sessionId);
    if (sessionId !== state.playbackSessionId) {
      return;
    }

    state.isSynthesizing = false;
    audioEl.src = audioUrl;
    audioEl.playbackRate = 1.0;

    setPlaybackPill("Playing", "ok");
    renderChunkList();

    // Start prefetching next chunk while this one plays
    prefetchNextChunk(index, sessionId);

    await audioEl.play();
  } catch (error) {
    if (sessionId !== state.playbackSessionId) {
      return;
    }
    state.isSynthesizing = false;
    state.isPlaying = false;
    state.isPaused = false;
    setPlaybackPill("Error", "error");
    renderChunkList();
    setBanner(
      error instanceof Error ? error.message : "Failed to synthesize speech.",
      "error"
    );
  }
}

async function jumpToChunk(index) {
  if (index < 0 || index >= state.chunks.length) {
    return;
  }
  await playChunk(index);
}

async function togglePlayPause() {
  if (state.chunks.length === 0) {
    return;
  }

  if (state.isPlaying && !state.isPaused) {
    audioEl.pause();
    state.isPaused = true;
    setPlaybackPill("Paused", "warn");
    renderChunkList();
    return;
  }

  if (state.isPaused && audioEl.src) {
    try {
      state.isPaused = false;
      state.isPlaying = true;
      setPlaybackPill("Playing", "ok");
      renderChunkList();
      await audioEl.play();
    } catch (error) {
      setBanner(error instanceof Error ? error.message : "Could not resume playback.", "error");
    }
    return;
  }

  const startIndex = state.currentIndex >= 0 ? state.currentIndex : 0;
  await playChunk(startIndex);
}

async function stopPlayback({ clearHighlight = true } = {}) {
  state.playbackSessionId += 1;
  audioEl.pause();
  audioEl.removeAttribute("src");
  audioEl.load();
  state.isPlaying = false;
  state.isPaused = false;
  state.isSynthesizing = false;
  setPlaybackPill("Idle", "neutral");
  clearAudioCache();
  renderChunkList();
  if (clearHighlight) {
    await clearPageHighlight();
  }
}

async function loadNewContent({
  sourceLabel,
  text,
  isMarkdown = false,
  blocks = [],
  images = [],
  visualSummary = "",
  screenshotOcrText = "",
  tabId = null,
  autoPlay = true
}) {
  if (tabId) {
    state.activeTabId = tabId;
  } else {
    const tab = await getActiveTab();
    state.activeTabId = tab?.id || null;
  }
  state.sourceLabel = sourceLabel;
  state.rawText = text || "";
  state.rawIsMarkdown = Boolean(isMarkdown);
  state.rawBlocks = Array.isArray(blocks) ? blocks : [];
  state.detectedImages = Array.isArray(images) ? images : [];
  state.visualSummary = visualSummary || "";
  state.screenshotOcrText = screenshotOcrText || "";

  renderImageInsights();
  await prepareReadingQueue({ autoPlay });
}

async function togglePicker() {
  if (state.isPicking) {
    state.isPicking = false;
    updatePickingUi();
    try {
      await sendToActiveTab({ type: "STOP_PICKER" }, state.activeTabId);
    } catch (_err) {
      // Ignore
    }
    setBanner("Element picker cancelled.", "info");
    return;
  }

  const tab = await getActiveTab();
  if (!tab || !tab.id) {
    setBanner("No active tab found.", "error");
    return;
  }
  state.activeTabId = tab.id;

  const response = await sendToActiveTab(
    {
      type: "START_PICKER",
      mode: state.settings.pickerMode
    },
    tab.id
  );

  if (!response || !response.ok) {
    setBanner(response?.error || "Could not start element picker on this tab.", "error");
    return;
  }

  state.isPicking = true;
  updatePickingUi();
  const modeText =
    state.settings.pickerMode === "block-only"
      ? "Click any block on the page to read just that block (Esc to cancel)."
      : "Click any element on the page to start reading from there onward (Esc to cancel).";
  setBanner(modeText, "info");
}

async function handleReadSelection() {
  const tab = await getActiveTab();
  if (!tab || !tab.id) {
    setBanner("No active tab found.", "error");
    return;
  }
  state.activeTabId = tab.id;

  const response = await sendToActiveTab({ type: "GET_SELECTION" }, tab.id);
  if (!response || !response.ok) {
    setBanner(response?.error || "Could not read selection from this tab.", "error");
    return;
  }

  const payload = response.payload || {};
  if (!payload.text) {
    setBanner("Highlight some text on the page first, then click Read Selection.", "warning");
    return;
  }

  await loadNewContent({
    sourceLabel: "Text Selection",
    text: payload.text,
    isMarkdown: false,
    blocks: [],
    images: payload.images || [],
    visualSummary: "",
    tabId: tab.id,
    autoPlay: true
  });
}

async function handleScanFirecrawl() {
  const tab = await getActiveTab();
  if (!tab || !tab.url) {
    setBanner("No active tab URL found.", "error");
    return;
  }
  if (/^(chrome|edge|about|chrome-extension):/i.test(tab.url)) {
    setBanner("Firecrawl can only scan http(s) webpages.", "warning");
    return;
  }

  els.scanFirecrawlBtn.disabled = true;
  setBanner("Scanning page & images with Firecrawl OCR...", "info");

  try {
    const body = {
      url: tab.url,
      include_image_descriptions: Boolean(state.settings.includeImages),
      run_screenshot_ocr: true
    };
    const localKey = (state.settings.firecrawlApiKey || "").trim();
    if (localKey) {
      body.firecrawl_api_key = localKey;
    }

    const response = await fetch(`${getBackendBaseUrl()}/api/analyze-page`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body)
    });

    if (!response.ok) {
      let detail = `HTTP ${response.status}`;
      try {
        const errJson = await response.json();
        detail = errJson.detail || errJson.error || detail;
      } catch (_err) {
        // Ignore non-JSON body
      }
      throw new Error(detail);
    }

    const data = await response.json();
    const images = Array.isArray(data.images) ? data.images : [];
    const sourceText = data.markdown || data.reading_text || data.text || "";
    const visualSummary = data.visual_summary || "";
    const screenshotOcrText = data.screenshot_ocr_text || "";

    await loadNewContent({
      sourceLabel: `Firecrawl OCR (${images.length} img${images.length === 1 ? "" : "s"})`,
      text: sourceText,
      isMarkdown: Boolean(data.markdown),
      blocks: [],
      images,
      visualSummary,
      screenshotOcrText,
      tabId: tab.id,
      autoPlay: true
    });
  } catch (error) {
    setBanner(
      `Firecrawl scan failed: ${error instanceof Error ? error.message : String(error)}`,
      "error"
    );
  } finally {
    els.scanFirecrawlBtn.disabled = false;
  }
}

async function handleOcrVisibleTab() {
  els.ocrTabBtn.disabled = true;
  setBanner("Capturing visible tab for visual OCR...", "info");

  try {
    const capture = await chrome.runtime.sendMessage({ type: "CAPTURE_VISIBLE_TAB" });
    if (!capture || !capture.ok || !capture.dataUrl) {
      throw new Error(capture?.error || "Tab screenshot capture failed.");
    }

    const base64Data = capture.dataUrl.includes(",")
      ? capture.dataUrl.split(",")[1]
      : capture.dataUrl;

    const response = await fetch(`${getBackendBaseUrl()}/api/ocr-image`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        image_base64: base64Data
      })
    });

    if (!response.ok) {
      let detail = `HTTP ${response.status}`;
      try {
        const errJson = await response.json();
        detail = errJson.detail || errJson.error || detail;
      } catch (_err) {
        // Ignore
      }
      throw new Error(detail);
    }

    const data = await response.json();
    const extractedText = (data.text || data.ocr_text || "").trim();
    const engineName = data.engine || data.method || "OCR";

    if (data.success === false || !extractedText) {
      setBanner(
        data.message || `No text detected in the visible tab screenshot (${engineName}).`,
        data.available === false ? "error" : "warning"
      );
      return;
    }

    await loadNewContent({
      sourceLabel: `Visible Tab OCR (${engineName})`,
      text: extractedText,
      isMarkdown: false,
      blocks: [],
      images: [
        {
          src: capture.url || "Visible tab capture",
          alt: "",
          ocr_text: extractedText
        }
      ],
      visualSummary: data.message || `Extracted visible text using ${engineName}.`,
      autoPlay: true
    });
  } catch (error) {
    setBanner(
      `Visible tab OCR failed: ${error instanceof Error ? error.message : String(error)}`,
      "error"
    );
  } finally {
    els.ocrTabBtn.disabled = false;
  }
}

async function executeContextMenuAction(action) {
  if (!action || !action.kind) {
    return;
  }
  if (action.kind === "read-selection" && action.text) {
    await loadNewContent({
      sourceLabel: "Context Menu Selection",
      text: action.text,
      isMarkdown: false,
      blocks: [],
      images: [],
      visualSummary: "",
      tabId: action.tabId || null,
      autoPlay: true
    });
  } else if (action.kind === "start-picker") {
    if (action.tabId) {
      state.activeTabId = action.tabId;
    }
    if (!state.isPicking) {
      await togglePicker();
    }
  }
}

async function consumePendingAction() {
  try {
    const response = await chrome.runtime.sendMessage({ type: "CONSUME_PENDING_ACTION" });
    if (response && response.ok && response.action) {
      await executeContextMenuAction(response.action);
    }
  } catch (_err) {
    // Ignore
  }
}

function bindEvents() {
  audioEl.addEventListener("ended", () => {
    (async () => {
      if (!state.isPlaying) {
        return;
      }
      const nextIndex = state.currentIndex + 1;
      if (nextIndex < state.chunks.length) {
        await playChunk(nextIndex);
      } else {
        state.isPlaying = false;
        state.isPaused = false;
        setPlaybackPill("Finished", "ok");
        renderChunkList();
        await clearPageHighlight();
      }
    })();
  });

  audioEl.addEventListener("error", () => {
    if (!state.isPlaying) {
      return;
    }
    state.isPlaying = false;
    state.isPaused = false;
    setPlaybackPill("Audio Error", "error");
    renderChunkList();
  });

  els.refreshHealthBtn.addEventListener("click", () => {
    checkBackendHealth();
  });

  const handleModeSelect = async (mode) => {
    await saveSettings({ pickerMode: mode });
    updatePickerModeUi();
    if (state.isPicking) {
      await sendToActiveTab({ type: "START_PICKER", mode }, state.activeTabId);
    }
  };

  els.modeFromHereBtn.addEventListener("click", () => {
    handleModeSelect("from-here");
  });

  els.modeBlockOnlyBtn.addEventListener("click", () => {
    handleModeSelect("block-only");
  });

  els.pickStartBtn.addEventListener("click", () => {
    togglePicker();
  });

  els.readSelectionBtn.addEventListener("click", () => {
    handleReadSelection();
  });

  els.scanFirecrawlBtn.addEventListener("click", () => {
    handleScanFirecrawl();
  });

  els.ocrTabBtn.addEventListener("click", () => {
    handleOcrVisibleTab();
  });

  els.includeImagesToggle.addEventListener("change", () => {
    (async () => {
      await saveSettings({ includeImages: els.includeImagesToggle.checked });
      if (state.rawText || state.detectedImages.length > 0) {
        await prepareReadingQueue({ autoPlay: false });
      }
    })();
  });

  els.playPauseBtn.addEventListener("click", () => {
    togglePlayPause();
  });

  els.stopBtn.addEventListener("click", () => {
    stopPlayback({ clearHighlight: true });
  });

  els.prevBtn.addEventListener("click", () => {
    if (state.currentIndex > 0) {
      playChunk(state.currentIndex - 1);
    }
  });

  els.nextBtn.addEventListener("click", () => {
    if (state.currentIndex < state.chunks.length - 1) {
      playChunk(state.currentIndex + 1);
    }
  });

  els.voiceSelect.addEventListener("change", () => {
    (async () => {
      const isCustom = els.voiceSelect.value === "__custom__";
      els.customVoiceRow.classList.toggle("hidden", !isCustom);
      await saveSettings({ voice: els.voiceSelect.value });
      clearAudioCache();
      renderChunkList();
    })();
  });

  els.customVoiceInput.addEventListener("change", () => {
    (async () => {
      await saveSettings({ customVoice: els.customVoiceInput.value.trim() });
      clearAudioCache();
      renderChunkList();
    })();
  });

  els.speedSlider.addEventListener("input", () => {
    const val = getEffectiveSpeed();
    els.speedValue.textContent = `${val.toFixed(2)}x`;
  });

  els.speedSlider.addEventListener("change", () => {
    (async () => {
      const val = getEffectiveSpeed();
      await saveSettings({ speed: val });
      clearAudioCache();
      renderChunkList();
    })();
  });

  els.toggleKeyVisibility.addEventListener("click", () => {
    const isHidden = els.firecrawlKeyInput.type === "password";
    els.firecrawlKeyInput.type = isHidden ? "text" : "password";
    els.toggleKeyVisibility.textContent = isHidden ? "Hide" : "Show";
  });

  els.settingsForm.addEventListener("submit", (event) => {
    event.preventDefault();
    (async () => {
      const url = els.backendUrlInput.value.trim().replace(/\/+$/, "") || DEFAULT_SETTINGS.backendUrl;
      const key = els.firecrawlKeyInput.value.trim();
      await saveSettings({ backendUrl: url, firecrawlApiKey: key });
      els.settingsStatus.textContent = "Testing connection...";
      const ok = await checkBackendHealth();
      els.settingsStatus.textContent = ok ? "Saved & connected!" : "Saved (backend unreachable)";
    })();
  });

  window.addEventListener("beforeunload", () => {
    clearAudioCache();
  });

  chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
    if (!message || !message.type) {
      return false;
    }

    if (message.type === "PICKER_RESULT") {
      (async () => {
        state.isPicking = false;
        updatePickingUi();
        const payload = message.payload || {};
        const modeLabel =
          payload.mode === "block-only" ? "Selected Block" : "From Picked Element";
        await loadNewContent({
          sourceLabel: modeLabel,
          text: payload.text || "",
          isMarkdown: false,
          blocks: payload.blocks || [],
          images: payload.images || [],
          visualSummary: "",
          tabId: sender?.tab?.id || state.activeTabId,
          autoPlay: true
        });
        sendResponse({ ok: true });
      })();
      return true;
    }

    if (message.type === "PICKER_CANCELLED") {
      state.isPicking = false;
      updatePickingUi();
      setBanner("Element picker cancelled.", "info");
      sendResponse({ ok: true });
      return false;
    }

    if (message.type === "CONTEXT_MENU_ACTION") {
      (async () => {
        // Clear pending storage entry so it is not re-executed
        await chrome.storage.session.remove("pendingSidePanelAction");
        await executeContextMenuAction(message.action);
        sendResponse({ ok: true });
      })();
      return true;
    }

    return false;
  });
}

async function init() {
  bindEvents();
  await loadSettings();
  renderImageInsights();
  renderChunkList();
  await checkBackendHealth();
  await consumePendingAction();
}

init();
