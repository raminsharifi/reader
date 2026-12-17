import {catalog, localURL, serverURL, serverVoices} from "./speech.mjs";

const $ = id => document.getElementById(id);
const dialog = $("preferences");
const provider = $("provider");
const endpoint = $("endpoint");
const model = $("model");
const voice = $("voice");
const customId = "__custom__";
const defaultProfile = {
  provider:"phonon", endpoint:localURL, model:"gradium/phonon-31m-en", voice:"Easton", voiceName:"Easton"
};
export const settings = {profile:defaultProfile, speed:1, includeImages:false, follow:true, compactPlayer:false, backendUrl:localURL};

export async function save(patch) {
  Object.assign(settings, patch);
  await chrome.storage.local.set({browserReaderSettings:settings});
}

function modelLabel(id) {
  if (id === "system") return "On-device voice";
  if (id === "gradium/phonon-31m-en") return "Phonon 31M";
  if (id === "naklecha/caramel-2") return "Caramel-2";
  return id;
}

function profileLabel() {
  const p = settings.profile;
  $("voice-name").textContent = p.voiceName || p.voice;
  const url = p.endpoint && new URL(p.endpoint);
  const remote = url && !["127.0.0.1", "localhost", "[::1]"].includes(url.hostname);
  $("model-name").textContent = (remote ? url.host + " · " : "") + modelLabel(p.model);
  $("profile").title = [p.model, p.voiceName, p.endpoint, "Choose model and voice"].filter(Boolean).join("\n");
}

function options(select, values, preferred) {
  select.replaceChildren(...values.map(v => new Option(v.name || v.id, v.id)));
  if (values.some(v => v.id === preferred)) select.value = preferred;
}

let models = [];
let discovery;
let voicesRequest;
function status(text, error = false) {
  $("connection").textContent = text;
  $("connection").toggleAttribute("data-error", error);
}

function resetCatalog() {
  discovery?.abort();
  voicesRequest?.abort();
  models = [];
  $("model-details").hidden = true;
  model.replaceChildren();
  voice.replaceChildren();
  $("custom-row").hidden = true;
  $("apply").disabled = true;
  model.disabled = voice.disabled = true;
}

function custom() {
  $("custom-row").hidden = voice.value !== customId;
  $("custom").required = voice.value === customId;
  $("apply").disabled = !model.value || !voice.value || (voice.value === customId && !$("custom").value.trim());
}

async function chooseModel() {
  voicesRequest?.abort();
  voicesRequest = new AbortController();
  const {signal} = voicesRequest;
  const entry = models.find(m => m.id === model.value);
  if (!entry) return;
  const details = $("model-details");
  const caramel = entry.id === "naklecha/caramel-2" && provider.value === "phonon";
  details.hidden = !caramel;
  details.textContent = caramel ? "English · 48 kHz · Female and male voices. Runs on the configured Phonon backend." : "";
  const profile = settings.profile;
  const same = entry.id === profile.model && provider.value === profile.provider &&
    (provider.value === "system" || serverURL(endpoint.value) === profile.endpoint);
  const preferred = same ? profile.voice : entry.default_voice;
  $("apply").disabled = voice.disabled = true;
  $("custom-row").hidden = true;
  voice.replaceChildren();
  let choices = entry.voices;
  let message = "Connected";
  if (provider.value === "cpp") {
    status("Finding voices…");
    try {
      choices = await serverVoices(serverURL(endpoint.value), entry.id, signal);
    } catch {
      if (signal.aborted) return;
      choices = [{id:"default"}];
      message = "Voice list unavailable. Use default or a custom ID.";
    }
  }
  if (signal.aborted) return;
  const known = choices.some(v => v.id === preferred);
  if (entry.allow_custom) choices = [...choices, {id:customId, name:"Custom voice…"}];
  $("custom").value = !known && same ? preferred : "";
  options(voice, choices, !known && same && entry.allow_custom ? customId : preferred);
  voice.disabled = false;
  status(message);
  custom();
}

async function refresh() {
  resetCatalog();
  discovery = new AbortController();
  const {signal} = discovery;
  status("Finding models…");
  try {
    const url = provider.value === "system" ? "" : serverURL(endpoint.value);
    const entries = await catalog(provider.value, url, signal);
    if (signal.aborted) return;
    models = entries;
    options(model, models.map(m => ({id:m.id, name:modelLabel(m.id)})), settings.profile.model);
    model.disabled = false;
    await chooseModel();
  } catch (error) {
    if (signal.aborted) return;
    status(error.message === "Failed to fetch" ? "Can’t connect. Check the address and start the server." : error.message, true);
  }
}

function source() {
  const system = provider.value === "system";
  const cpp = provider.value === "cpp";
  endpoint.value = cpp ? settings.cppUrl || "" : settings.backendUrl;
  $("model-row").hidden = $("url-row").hidden = system;
  endpoint.disabled = system;
  $("privacy").textContent = system ? "Use an installed local voice without a speech server."
    : cpp ? "This server receives the text you play. Enter its base URL and refresh to list registered models."
    : "Start ./start.sh for local speech. Sentences go to the address above. OCR tools also use this address.";
  changed();
  if (system || endpoint.value) refresh();
}

function changed() {
  resetCatalog();
  status("Refresh to load models.");
}

export function openSettings() {
  provider.value = settings.profile.provider;
  dialog.showModal();
  source();
}

export async function initSettings(onProfile, onRate) {
  const stored = (await chrome.storage.local.get("browserReaderSettings")).browserReaderSettings || {};
  Object.assign(settings, stored);
  if (!stored.profile) {
    const voiceId = (stored.voice === customId ? stored.customVoice : stored.voice) || "Easton";
    try { settings.backendUrl = serverURL(settings.backendUrl); } catch { settings.backendUrl = localURL; }
    settings.profile = {...defaultProfile, endpoint:settings.backendUrl, voice:voiceId, voiceName:voiceId};
  }
  profileLabel();
  // Trigger asynchronous OS voice enumeration before the user opens settings.
  speechSynthesis.getVoices();
  speechSynthesis.addEventListener("voiceschanged", () => {
    if (dialog.open && provider.value === "system" && !voice.value) refresh();
  });
  for (const id of ["profile", "settings"]) $(id).onclick = openSettings;
  for (const button of document.querySelectorAll(".close")) button.onclick = () => button.closest("dialog").close();
  dialog.onclose = () => { if (!dialog.open) resetCatalog(); };
  provider.onchange = source;
  endpoint.oninput = changed;
  $("connect").onclick = refresh;
  model.onchange = chooseModel;
  voice.onchange = custom;
  $("custom").oninput = custom;
  $("settings-form").onsubmit = event => {
    event.preventDefault();
    if ($("apply").disabled) return;
    const id = voice.value === customId ? $("custom").value.trim() : voice.value;
    const profile = {
      provider:provider.value, endpoint:provider.value === "system" ? "" : serverURL(endpoint.value),
      model:model.value, voice:id, voiceName:voice.value === customId ? id : voice.selectedOptions[0].text
    };
    const patch = {profile};
    if (provider.value === "cpp") patch.cppUrl = profile.endpoint;
    if (provider.value === "phonon") patch.backendUrl = profile.endpoint;
    const hasChanged = JSON.stringify(profile) !== JSON.stringify(settings.profile);
    save(patch);
    profileLabel();
    dialog.close();
    if (hasChanged) onProfile();
  };

  const speed = $("speed");
  for (let n = 10; n <= 40; n++) speed.add(new Option(n / 20 + "×", n / 20));
  speed.value = settings.speed;
  $("rate").textContent = settings.speed + "×";
  speed.onchange = () => {
    const rate = Number(speed.value);
    $("rate").textContent = rate + "×";
    save({speed:rate});
    onRate(rate);
  };
}
