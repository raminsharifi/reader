import {Narrator, request} from "./speech.mjs";
import {initSettings, openSettings, save, settings} from "./settings.js";

const $ = id => document.getElementById(id);
const queue = $("queue");
const seek = $("seek");
const motion = matchMedia("(prefers-reduced-motion: reduce)");
let active, source, port, operation, bookmark, previous, windowId;
const narrator = new Narrator(updatePlayer, speechError);

function drawWave() {
  const paths = [];
  for (let i = 0; i < 32; i++) {
    const path = document.createElementNS("http://www.w3.org/2000/svg", "path");
    const t = i / 31;
    const points = [];
    for (let x = 0; x <= 340; x += 2) {
      const u = x / 340;
      const phase = 2 * Math.PI * (u * 2.45 - .19 + t * .52);
      const envelope = Math.sin(u * Math.PI) ** 1.8;
      const y = 75 + envelope * (Math.sin(phase) * (51 - 23 * t) + Math.cos(phase * 1.65 + t) * 12 + (t - .5) * 38);
      points.push(x + "," + y.toFixed(2));
    }
    path.setAttribute("d", "M" + points.join(" L"));
    path.setAttribute("opacity", .34 + .48 * Math.cos(Math.PI * t) ** 2);
    paths.push(path);
  }
  $("curves").replaceChildren(...paths);
}

function notice(text = "", label = "Dismiss", action = () => notice()) {
  $("notice").hidden = !text;
  $("notice").querySelector("span").textContent = text;
  $("notice-action").textContent = label;
  $("notice-action").onclick = action;
}

function speechError(error) {
  const offline = error.message === "Failed to fetch";
  const reason = offline ? "Can’t reach the speech server. Start it or choose an on-device voice." :
    error.name === "TimeoutError" ? "The speech server took too long." : error.message;
  notice(reason, "Settings", openSettings);
}

function showSource() {
  const tab = source || active;
  let host = "";
  try { host = new URL(tab.url).hostname.replace(/^www\./, ""); } catch {}
  $("domain").textContent = [tab?.label, host || "Current tab"].filter(Boolean).join(" · ");
  $("title").title = $("title").textContent = tab?.title || "Read this tab";
  $("switch").hidden = !source || !active || source.id === active.id;
}

async function syncTab() {
  const [tab] = await chrome.tabs.query({active:true, windowId});
  active = tab;
  if (source && source.id === tab?.id && source.url !== tab.url) stop();
  showSource();
}

function follow(index) {
  port?.postMessage({type:"highlight", index, follow:settings.follow});
}

function renderQueue(lines) {
  const fragment = document.createDocumentFragment();
  lines.forEach((text, i) => {
    const li = document.createElement("li");
    const button = document.createElement("button");
    button.dir = "auto";
    button.textContent = text;
    button.dataset.index = i;
    li.append(button);
    fragment.append(li);
  });
  queue.replaceChildren(fragment);
  seek.max = Math.max(1, lines.length - 1);
  previous = null;
}

function updatePlayer(phase, index) {
  if ("mediaSession" in navigator) {
    navigator.mediaSession.playbackState = phase === "playing" ? "playing" :
      phase === "idle" || phase === "finished" ? "none" : "paused";
  }
  if (phase === "idle") return;
  const count = narrator.lines.length;
  const done = phase === "finished";
  const running = phase === "playing" || phase === "loading";
  $("status").textContent = ({
    loading:"Preparing…", playing:"Reading", paused:"Paused", stopped:"Paused", finished:"Finished", error:"Stopped"
  })[phase];
  $("position").textContent = (index + 1) + " / " + count;
  // The current sentence counts as read when its audio finishes.
  const read = done ? count : index;
  const progress = $("progress");
  progress.max = count;
  progress.value = read;
  const percent = Math.floor(100 * read / count);
  $("percent").textContent = percent + "%";
  const action = running ? "Pause" : done ? "Replay" : phase === "error" ? "Retry" : "Play";
  $("toggle").title = action;
  $("toggle").setAttribute("aria-label", action);
  $("toggle").querySelector("use").setAttribute("href", running ? "#pause" : "#play");
  $("prev").disabled = index === 0;
  $("next-btn").disabled = index === count - 1;
  seek.disabled = count < 2;
  seek.value = index;
  seek.setAttribute("aria-valuetext", "Sentence " + (index + 1) + " of " + count);
  if (done || phase === "error") follow(-1);
  if (done && bookmark) chrome.storage.session.remove(bookmark.key);
  if (phase === "playing" || phase === "loading") {
    const current = queue.children[index].firstChild;
    if (previous !== current) {
      previous?.removeAttribute("aria-current");
      previous = current;
      current.setAttribute("aria-current", "true");
      current.scrollIntoView({block:"center", behavior:motion.matches ? "instant" : "smooth"});
    }
    if (phase === "playing") {
      follow(index);
      if (bookmark) chrome.storage.session.set({[bookmark.key]:{hash:bookmark.hash, index}});
    }
  }
}

function stop() {
  operation?.abort();
  operation = null;
  port?.disconnect();
  port = null;
  narrator.stop();
  bookmark = source = previous = null;
  $("status").textContent = "";
  queue.replaceChildren();
  $("reading").hidden = true;
  $("ready").hidden = false;
  $("ready").inert = false;
  document.body.classList.remove("loaded");
  notice();
  showSource();
}

async function load(data, signal, resume) {
  if (signal.aborted) return;
  if (data.cancelled) return stop();
  if (data.error) throw new Error(data.error);
  const lines = data.sentences;
  if (!lines?.length) throw new Error("No readable text found. Try a selection or visible text OCR.");
  let index = 0;
  if (resume !== undefined) {
    const key = "phonon-position-" + source.id;
    const bytes = new TextEncoder().encode(source.url + "\n" + lines.join("\n"));
    const digest = await crypto.subtle.digest("SHA-256", bytes);
    const hash = Array.from(new Uint8Array(digest)).join(".");
    const position = (await chrome.storage.session.get(key))[key];
    if (signal.aborted) return;
    bookmark = {key, hash};
    if (resume && position?.hash === hash && position.index < lines.length) index = position.index;
  }
  source.lang = data.lang?.split("-")[0] || "en";
  source.title = data.title || source.title;
  showSource();
  notice();
  renderQueue(lines);
  $("ready").hidden = true;
  $("reading").hidden = false;
  document.body.classList.add("loaded");
  narrator.load(lines, index, settings.profile, source.lang, settings.speed);
}

async function connectPage(tab) {
  const ping = await chrome.tabs.sendMessage(tab.id, {type:"PHONON_PING"}, {frameId:0}).catch(() => false);
  if (!ping) {
    const target = {tabId:tab.id};
    await chrome.scripting.insertCSS({target, files:["picker.css"]});
    await chrome.scripting.executeScript({target, files:["reader-text.js", "content.js"]});
  }
}

async function scan(tab, kind, signal) {
  const ocr = kind === "ocr";
  const url = settings.backendUrl + (ocr ? "/api/ocr-image" : "/api/analyze-page");
  let body;
  if (ocr) {
    const image = await chrome.tabs.captureVisibleTab(windowId, {format:"png"});
    const [current] = await chrome.tabs.query({windowId, active:true});
    if (current?.id !== tab.id || current.url !== tab.url) throw new Error("Tab changed. Please try again.");
    body = {image_base64:image};
  } else {
    if (!/^https?:/.test(tab.url)) throw new Error("Firecrawl needs a public web address.");
    body = {
      url:tab.url, include_image_descriptions:settings.includeImages, run_screenshot_ocr:true,
      firecrawl_api_key:$("api-key").value.trim() || undefined
    };
  }
  const result = await request(url, {body, signal});
  const text = result.chunks?.length
    ? result.chunks.map(chunk => chunk.text).join("\n")
    : result.reading_text || result.text || "";
  const sentences = [...phononSentences(text)].map(s => s.text);
  if (!sentences.length) throw new Error(result.message || "No text detected.");
  return {sentences};
}

async function read(kind = "tab", resume = true, expected) {
  $("extras").close();
  stop();
  operation = new AbortController();
  const {signal} = operation;
  const fail = error => {
    if (signal.aborted) return;
    stop();
    notice(error.message === "Failed to fetch" ? "Can’t reach the Phonon backend." : error.message);
  };
  try {
    const [tab] = await chrome.tabs.query({windowId, active:true});
    if (signal.aborted) return;
    if (!tab || (expected && (tab.id !== expected.tabId || tab.url !== expected.url))) {
      throw new Error("Tab changed. Please try again.");
    }
    if (!/^(https?|file):/.test(tab.url)) throw new Error("Open a regular webpage to read it.");
    active = tab;
    source = {...tab, label:({selection:"Selection", pick:"From here", block:"Block", scan:"Firecrawl", ocr:"OCR"})[kind]};
    showSource();
    $("ready").inert = true;
    notice("Preparing tab…", "Cancel", stop);
    if (kind === "ocr" || kind === "scan") {
      return await load(await scan(tab, kind, signal), signal);
    }
    await connectPage(tab);
    if (signal.aborted) return;
    port = chrome.tabs.connect(tab.id, {frameId:0, name:"phonon-reading"});
    port.onDisconnect.addListener(() => {
      if (!signal.aborted) { stop(); syncTab(); }
    });
    port.onMessage.addListener(data => load(data, signal, kind === "tab" ? resume : undefined).catch(fail));
    const picking = kind === "pick" || kind === "block";
    if (picking) notice("Click text on the page to begin.", "Cancel", stop);
    port.postMessage({
      type:picking ? "pick" : kind, mode:kind === "block" ? "block-only" : "from-here",
      url:tab.url, includeImages:settings.includeImages
    });
  } catch (error) { fail(error); }
}

function setFollow(value) {
  $("scroll").checked = value;
  $("follow").setAttribute("aria-pressed", value);
}

function jump(index) {
  notice();
  narrator.seek(index);
}

function setCompactPlayer(compact) {
  const button = $("compact-player");
  const label = compact ? "Expand player" : "Minimize player";
  $("transport").classList.toggle("compact", compact);
  button.setAttribute("aria-expanded", String(!compact));
  button.setAttribute("aria-label", label);
  button.title = label;
  seek.hidden = $("follow").hidden = compact;
}

function bind() {
  if ("mediaSession" in navigator) {
    const controls = {
      play: () => { if (!["playing", "loading"].includes(narrator.phase)) narrator.toggle(); },
      pause: () => { if (["playing", "loading"].includes(narrator.phase)) narrator.toggle(); },
      previoustrack: () => jump(narrator.index - 1),
      nexttrack: () => jump(narrator.index + 1),
      stop
    };
    for (const [action, handler] of Object.entries(controls)) {
      navigator.mediaSession.setActionHandler(action, handler);
    }
  }
  $("read").onclick = $("switch").onclick = () => read();
  $("selection").onclick = () => read("selection");
  $("pick-start").onclick = () => read("pick");
  $("pick-block").onclick = () => read("block");
  $("fresh").onclick = () => read("tab", false);
  $("tools").onclick = () => $("extras").showModal();
  $("ocr").onclick = () => read("ocr");
  $("scan").onclick = () => read("scan");
  $("api-key").value = settings.firecrawlApiKey || "";
  $("api-key").onchange = event => save({firecrawlApiKey:event.target.value.trim()});
  $("images").checked = settings.includeImages;
  $("images").onchange = event => save({includeImages:event.target.checked});
  $("prev").onclick = () => jump(narrator.index - 1);
  $("next-btn").onclick = () => jump(narrator.index + 1);
  $("stop").onclick = stop;
  $("toggle").onclick = () => { notice(); narrator.toggle(); };
  queue.onclick = e => {
    const button = e.target.closest("button");
    if (button) jump(Number(button.dataset.index));
  };
  seek.onchange = () => jump(Number(seek.value));
  setCompactPlayer(settings.compactPlayer);
  $("compact-player").onclick = () => {
    const compact = !settings.compactPlayer;
    save({compactPlayer:compact});
    setCompactPlayer(compact);
  };
  setFollow(settings.follow);
  $("scroll").onchange = $("follow").onclick = () => {
    save({follow:!settings.follow});
    setFollow(settings.follow);
    if (settings.follow && narrator.lines && narrator.phase !== "finished") follow(narrator.index);
  };
  document.addEventListener("keydown", event => {
    if (event.altKey || event.ctrlKey || event.metaKey || document.querySelector("dialog[open]")) return;
    if (event.key === "Escape" && source) stop();
    if (!narrator.lines || event.target.matches("input, select")) return;
    if (event.code === "Space" && !event.target.closest("button")) $("toggle").click();
    else if (event.key === "ArrowLeft") $("prev").click();
    else if (event.key === "ArrowRight") $("next-btn").click();
    else return;
    event.preventDefault();
  });
  chrome.tabs.onActivated.addListener(info => { if (info.windowId === windowId) syncTab(); });
  chrome.tabs.onUpdated.addListener((id, change, tab) => {
    if (source?.id === id && (change.status === "loading" || (change.url && change.url !== source.url))) stop();
    if (tab.windowId === windowId && tab.active && (change.title || change.url || change.status)) syncTab();
  });
  chrome.tabs.onRemoved.addListener(id => { if (id === source?.id) stop(); });
  window.addEventListener("pagehide", stop);
}

async function init() {
  drawWave();
  windowId = (await chrome.windows.getCurrent()).id;
  await initSettings(() => {
    notice();
    narrator.setProfile(settings.profile);
  }, rate => narrator.setSpeed(rate));
  bind();
  await syncTab();
  const key = "phonon-action-" + windowId;
  let last;
  function consume(action) {
    if (!action || action.id === last) return;
    last = action.id;
    chrome.storage.session.remove(key);
    if (Date.now() - action.time < 10000) read(action.kind, true, action);
  }
  chrome.storage.session.onChanged.addListener(changes => consume(changes[key]?.newValue));
  consume((await chrome.storage.session.get(key))[key]);
}

init().catch(error => notice(error.message));
