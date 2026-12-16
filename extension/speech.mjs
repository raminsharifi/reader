export const localURL = "http://127.0.0.1:8765";

export function serverURL(value) {
  const url = new URL(value);
  if (!["http:", "https:"].includes(url.protocol) || url.username || url.password || url.search || url.hash) {
    throw new Error("Use an HTTP or HTTPS server address without credentials or query parameters.");
  }
  return url.href.replace(/\/+$/, "");
}

export async function request(url, {body, signal, audio = false, timeout = 120000} = {}) {
  const deadline = AbortSignal.timeout(timeout);
  const response = await fetch(url, {
    method: body ? "POST" : "GET", credentials: "omit", redirect: "error", cache: "no-store",
    signal: signal ? AbortSignal.any([signal, deadline]) : deadline,
    ...(body && {headers: {"Content-Type":"application/json"}, body: JSON.stringify(body)})
  });
  if (!response.ok) {
    const data = await response.json().catch(() => ({}));
    throw new Error(String(data.detail || data.error?.message || data.message || "Server error " + response.status).slice(0, 250));
  }
  if (!audio) return response.json();
  const blob = await response.blob();
  if (blob.size < 44 || await blob.slice(0, 4).text() !== "RIFF" || await blob.slice(8, 12).text() !== "WAVE") {
    throw new Error("The speech server did not return WAV audio.");
  }
  return blob;
}

function voices(items = []) {
  return items.map(v => typeof v === "string" ? {id:v, name:v} : v).filter(v => v?.id);
}

export async function catalog(provider, endpoint, signal) {
  if (provider === "system") {
    const local = speechSynthesis.getVoices().filter(v => v.localService);
    if (!local.length) throw new Error("No local system voices found. Install a voice or refresh.");
    return [{id:"system", voices:local.map(v => ({id:v.voiceURI, name:v.name + " · " + v.lang}))}];
  }
  if (provider === "cpp") {
    const result = await request(endpoint + "/v1/models", {signal, timeout:10000});
    const models = result.data?.filter(m => m.id && (!m.task || m.task === "tts") && (!m.mode || m.mode === "offline"));
    if (!models?.length) throw new Error("No registered offline TTS models. Load a model on the audio.cpp server, then refresh.");
    return models.map(({id}) => ({id, allow_custom:true}));
  }
  const payload = await request(endpoint + "/api/voices", {signal, timeout:10000});
  const models = payload.models || [{...payload, id:payload.model?.replace(/^hf:\/\//, "")}];
  if (!models.length || !models.every(m => m.id && Array.isArray(m.voices))) {
    throw new Error("No Phonon models found. Check the server address.");
  }
  return models.map(m => ({...m, voices:voices(m.voices)}));
}

export async function serverVoices(endpoint, model, signal) {
  const result = await request(endpoint + "/v1/audio/voices?model=" + encodeURIComponent(model), {signal, timeout:8000});
  return voices(["default", ...result.voices.filter(v => v !== "default")]);
}

export function synthesize(profile, text, lang, signal) {
  const {provider, endpoint, model, voice} = profile;
  // Rate is controlled live by HTMLAudioElement, so it must not be applied twice.
  const cpp = provider === "cpp";
  const body = cpp
    ? {model, input:text, response_format:"wav", ...(voice !== "default" && {voice})}
    : {model, text, voice, lang, speed:1};
  return request(endpoint + (cpp ? "/v1/audio/speech" : "/api/tts"), {body, signal, audio:true});
}

// Each read owns its utterances and one lookahead. Only the current generation can
// install or advance audio. Blob URLs live for exactly one playing sentence.
export class Narrator {
  constructor(change, fail, render = synthesize) {
    this.change = change;
    this.fail = fail;
    this.render = render;
    this.generation = 0;
    this.phase = "idle";
    this.index = 0;
  }

  setPhase(phase) {
    this.phase = phase;
    this.change(phase, this.index);
  }

  release() {
    this.generation++;
    if (this.utterance) {
      this.utterance = null;
      speechSynthesis.cancel();
    }
    if (this.audio) {
      this.audio.pause();
      this.audio.removeAttribute("src");
      URL.revokeObjectURL(this.url);
      this.audio = null;
    }
  }

  cancel() {
    this.release();
    this.controller?.abort();
    this.prefetch = null;
  }

  stop() {
    this.cancel();
    this.lines = null;
    this.index = 0;
    this.setPhase("idle");
  }

  load(lines, index, profile, lang, speed) {
    this.cancel();
    this.lines = lines;
    this.profile = profile;
    this.lang = lang;
    this.speed = speed;
    this.controller = new AbortController();
    this.play(index);
  }

  setProfile(profile) {
    this.profile = profile;
    if (!this.lines) return;
    if (["loading", "playing", "error"].includes(this.phase)) {
      this.seek(this.index);
    } else {
      this.cancel();
      if (this.phase !== "finished") this.setPhase("stopped");
    }
  }

  seek(index) {
    if (!this.lines || index < 0 || index >= this.lines.length) return;
    this.cancel();
    this.controller = new AbortController();
    this.play(index);
  }

  toggle() {
    if (!this.lines) return;
    if (this.phase === "playing" || this.phase === "loading") {
      this.audio?.pause();
      if (this.utterance) speechSynthesis.pause();
      this.setPhase("paused");
    } else if (this.phase === "paused") {
      this.setPhase("loading");
      if (this.audio) this.startAudio(this.generation);
      if (this.utterance) {
        speechSynthesis.resume();
        this.setPhase("playing");
      }
    } else {
      this.seek(this.phase === "finished" ? 0 : this.index);
    }
  }

  setSpeed(speed) {
    this.speed = speed;
    if (this.audio) this.audio.playbackRate = speed;
    if (this.utterance) {
      if (this.phase === "paused") {
        this.release();
        this.setPhase("stopped");
      } else this.seek(this.index);
    }
  }

  async startAudio(token) {
    try {
      await this.audio.play();
      if (token === this.generation && this.phase === "loading") this.setPhase("playing");
    } catch (error) {
      if (token === this.generation && this.phase !== "paused") this.error(error);
    }
  }

  error(error) {
    this.cancel();
    this.setPhase("error");
    this.fail(error);
  }

  async play(index) {
    this.release();
    if (index === this.lines.length) {
      this.setPhase("finished");
      return;
    }
    this.index = index;
    this.setPhase("loading");
    const token = this.generation;
    const advance = () => {
      if (token !== this.generation) return;
      if (this.phase === "paused") {
        this.cancel();
        this.setPhase("stopped");
        return;
      }
      this.play(index + 1);
    };
    try {
      if (this.profile.provider === "system") {
        const voice = speechSynthesis.getVoices().find(v => v.localService && v.voiceURI === this.profile.voice);
        if (!voice) throw new Error("Choose an installed system voice.");
        const utterance = new SpeechSynthesisUtterance(this.lines[index]);
        this.utterance = utterance;
        utterance.voice = voice;
        utterance.lang = voice.lang;
        utterance.rate = this.speed;
        utterance.onstart = () => {
          if (token !== this.generation) return;
          if (this.phase === "paused") speechSynthesis.pause();
          else this.setPhase("playing");
        };
        utterance.onend = advance;
        utterance.onerror = e => {
          if (token === this.generation) this.error(new Error("Speech failed (" + e.error + ")."));
        };
        speechSynthesis.resume();
        speechSynthesis.speak(utterance);
        return;
      }
      const render = i => this.render(this.profile, this.lines[i], this.lang, this.controller.signal);
      const cached = this.prefetch;
      this.prefetch = null;
      const blob = await (cached || render(index));
      if (token !== this.generation) return;
      const audio = this.audio = new Audio();
      this.url = URL.createObjectURL(blob);
      audio.onended = advance;
      audio.onerror = () => {
        if (token === this.generation) this.error(new Error("Could not decode this sentence."));
      };
      audio.src = this.url;
      audio.preservesPitch = true;
      audio.playbackRate = this.speed;
      if (this.phase !== "paused") await this.startAudio(token);
      if (token === this.generation && this.phase === "playing" && index + 1 < this.lines.length) {
        this.prefetch = render(index + 1);
        this.prefetch.catch(() => {}); // Report only when this sentence becomes current.
      }
    } catch (error) {
      if (token === this.generation) this.error(error);
    }
  }
}
