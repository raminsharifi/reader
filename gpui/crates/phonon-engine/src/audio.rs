use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, SyncSender};
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use rodio::buffer::SamplesBuffer;
use rodio::{OutputStream, OutputStreamHandle, Sink, Source};

use crate::error::EngineResult;
use crate::wsola_wav::decode_wav_to_pcm16;

/// Bounded LRU capacity for decoded `(text, voice, speed_centi)` speech buffers.
pub const AUDIO_CACHE_CAPACITY: usize = 20;

/// Cache key identifying a synthesized speech utterance at a specific quantized speed.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct AudioCacheKey {
    pub text: String,
    pub voice: String,
    pub speed_centi: u32,
}

impl AudioCacheKey {
    pub fn new(text: impl Into<String>, voice: impl Into<String>, speed: f64) -> Self {
        let centi = if speed.is_finite() && speed > 0.0 {
            (speed * 100.0).round().clamp(1.0, 10_000.0) as u32
        } else {
            100
        };
        Self {
            text: text.into(),
            voice: voice.into(),
            speed_centi: centi,
        }
    }
}

/// Decoded mono PCM16 audio buffer stored in `AudioPlayer`'s 20-entry LRU cache.
#[derive(Debug, Clone)]
pub struct DecodedAudio {
    pub samples: Vec<i16>,
    pub sample_rate: u32,
}

impl DecodedAudio {
    pub fn duration(&self) -> Duration {
        if self.sample_rate == 0 || self.samples.is_empty() {
            return Duration::ZERO;
        }
        Duration::from_secs_f64((self.samples.len() as f64) / f64::from(self.sample_rate))
    }

    fn to_f32_vec(&self) -> Vec<f32> {
        self.samples
            .iter()
            .map(|&s| f32::from(s) / 32768.0)
            .collect()
    }
}

struct CompletionNotifyingSource<S> {
    inner: S,
    cancelled: Arc<AtomicBool>,
    fired: bool,
    on_done: Option<Arc<dyn Fn() + Send + Sync>>,
}

impl<S: Source<Item = f32>> Iterator for CompletionNotifyingSource<S> {
    type Item = f32;

    fn next(&mut self) -> Option<Self::Item> {
        match self.inner.next() {
            Some(sample) => Some(sample),
            None => {
                if !self.fired {
                    self.fired = true;
                    if !self.cancelled.load(Ordering::Acquire)
                        && let Some(cb) = self.on_done.take()
                    {
                        cb();
                    }
                }
                None
            }
        }
    }
}

impl<S: Source<Item = f32>> Source for CompletionNotifyingSource<S> {
    fn current_frame_len(&self) -> Option<usize> {
        self.inner.current_frame_len()
    }

    fn channels(&self) -> u16 {
        self.inner.channels()
    }

    fn sample_rate(&self) -> u32 {
        self.inner.sample_rate()
    }

    fn total_duration(&self) -> Option<Duration> {
        self.inner.total_duration()
    }
}

enum ActivePlayback {
    Rodio {
        sink: Sink,
        cancel_cb: Arc<AtomicBool>,
    },
    Headless {
        total_duration: Duration,
        accumulated: Duration,
        resumed_at: Option<Instant>,
        paused: bool,
        notified_done: bool,
    },
}

struct PlayerInner {
    active: Option<ActivePlayback>,
    pre_mute_volume: f32,
    muted: bool,
    lru_cache: VecDeque<(AudioCacheKey, Arc<DecodedAudio>)>,
    on_finished: Option<Arc<dyn Fn() + Send + Sync>>,
}

impl PlayerInner {
    fn effective_volume(&self) -> f32 {
        if self.muted {
            0.0
        } else {
            self.pre_mute_volume
        }
    }

    fn check_headless_completion(&mut self) -> Option<Arc<dyn Fn() + Send + Sync>> {
        if let Some(ActivePlayback::Headless {
            total_duration,
            accumulated,
            resumed_at,
            paused,
            notified_done,
        }) = &mut self.active
        {
            if *paused {
                return None;
            }
            let live = resumed_at.map(|t| t.elapsed()).unwrap_or(Duration::ZERO);
            if *accumulated + live >= *total_duration && !*notified_done {
                *notified_done = true;
                return self.on_finished.clone();
            }
        }
        None
    }
}

/// Thread-safe native audio playback engine built on `rodio` with graceful headless/no-device
/// fallback, live volume/mute control, and a bounded 20-entry decoded PCM LRU cache.
pub struct AudioPlayer {
    stream_handle: Option<OutputStreamHandle>,
    shutdown_tx: Option<SyncSender<()>>,
    owner_thread: Option<JoinHandle<()>>,
    inner: Mutex<PlayerInner>,
}

impl Default for AudioPlayer {
    fn default() -> Self {
        Self::new()
    }
}

impl AudioPlayer {
    /// Initialize a native `AudioPlayer`, falling back seamlessly to headless virtual-clock mode
    /// if no audio output device is available (e.g. headless CI servers).
    pub fn new() -> Self {
        let (init_tx, init_rx) = mpsc::sync_channel::<Option<OutputStreamHandle>>(1);
        let (shutdown_tx, shutdown_rx) = mpsc::sync_channel::<()>(1);

        let builder = thread::Builder::new().name("phonon-audio-device".to_string());
        let spawn_res = builder.spawn(move || match OutputStream::try_default() {
            Ok((_stream, handle)) => {
                let _ = init_tx.send(Some(handle));
                // Keep `_stream` alive on this dedicated thread until `AudioPlayer` drops.
                let _ = shutdown_rx.recv();
            }
            Err(_) => {
                let _ = init_tx.send(None);
            }
        });

        let (stream_handle, active_shutdown, owner_thread) = match spawn_res {
            Ok(join_handle) => match init_rx.recv() {
                Ok(Some(handle)) => (Some(handle), Some(shutdown_tx), Some(join_handle)),
                _ => {
                    let _ = join_handle.join();
                    (None, None, None)
                }
            },
            Err(_) => (None, None, None),
        };

        Self {
            stream_handle,
            shutdown_tx: active_shutdown,
            owner_thread,
            inner: Mutex::new(PlayerInner {
                active: None,
                pre_mute_volume: 1.0,
                muted: false,
                lru_cache: VecDeque::with_capacity(AUDIO_CACHE_CAPACITY),
                on_finished: None,
            }),
        }
    }

    /// Construct a deterministic headless `AudioPlayer` without opening OS audio hardware.
    pub fn new_headless() -> Self {
        Self {
            stream_handle: None,
            shutdown_tx: None,
            owner_thread: None,
            inner: Mutex::new(PlayerInner {
                active: None,
                pre_mute_volume: 1.0,
                muted: false,
                lru_cache: VecDeque::with_capacity(AUDIO_CACHE_CAPACITY),
                on_finished: None,
            }),
        }
    }

    /// Return `true` when running in headless virtual-clock mode without an OS audio device.
    pub fn is_headless(&self) -> bool {
        self.stream_handle.is_none()
    }

    /// Register a callback fired automatically when an active utterance finishes playing naturally.
    pub fn set_on_finished<F>(&self, callback: F)
    where
        F: Fn() + Send + Sync + 'static,
    {
        if let Ok(mut guard) = self.inner.lock() {
            guard.on_finished = Some(Arc::new(callback));
        }
    }

    /// Clear any registered `on_finished` callback.
    pub fn clear_on_finished(&self) {
        if let Ok(mut guard) = self.inner.lock() {
            guard.on_finished = None;
        }
    }

    /// Look up a decoded buffer in the bounded 20-entry LRU cache, promoting it to MRU on hit.
    pub fn get_cached(&self, text: &str, voice: &str, speed: f64) -> Option<Arc<DecodedAudio>> {
        let key = AudioCacheKey::new(text, voice, speed);
        let mut guard = self.inner.lock().ok()?;
        let pos = guard.lru_cache.iter().position(|(k, _)| *k == key)?;
        let (k, val) = guard.lru_cache.remove(pos)?;
        guard.lru_cache.push_back((k, val.clone()));
        Some(val)
    }

    /// Insert a decoded buffer into the bounded 20-entry LRU cache, evicting the oldest entry if full.
    pub fn put_cached(
        &self,
        text: &str,
        voice: &str,
        speed: f64,
        samples: Vec<i16>,
        sample_rate: u32,
    ) -> Arc<DecodedAudio> {
        let key = AudioCacheKey::new(text, voice, speed);
        let decoded = Arc::new(DecodedAudio {
            samples,
            sample_rate,
        });
        if let Ok(mut guard) = self.inner.lock() {
            if let Some(pos) = guard.lru_cache.iter().position(|(k, _)| *k == key) {
                guard.lru_cache.remove(pos);
            } else {
                while guard.lru_cache.len() >= AUDIO_CACHE_CAPACITY {
                    guard.lru_cache.pop_front();
                }
            }
            guard.lru_cache.push_back((key, decoded.clone()));
        }
        decoded
    }

    /// Return the current number of entries in the decoded audio LRU cache (`<= 20`).
    pub fn cache_len(&self) -> usize {
        self.inner
            .lock()
            .map(|g| g.lru_cache.len())
            .unwrap_or(0)
    }

    /// Clear all cached decoded audio buffers.
    pub fn clear_cache(&self) {
        if let Ok(mut guard) = self.inner.lock() {
            guard.lru_cache.clear();
        }
    }

    /// Play a cached utterance immediately on LRU hit, or run `synthesize` to decode, cache, and play.
    pub fn play_cached_or_synthesize<F>(
        &self,
        text: &str,
        voice: &str,
        speed: f64,
        synthesize: F,
    ) -> EngineResult<()>
    where
        F: FnOnce() -> EngineResult<Vec<u8>>,
    {
        if let Some(cached) = self.get_cached(text, voice, speed) {
            return self.play_decoded(&cached);
        }
        let wav_bytes = synthesize()?;
        let (samples, sample_rate) = decode_wav_to_pcm16(&wav_bytes)?;
        let cached = self.put_cached(text, voice, speed, samples, sample_rate);
        self.play_decoded(&cached)
    }

    /// Decode a RIFF/WAVE byte buffer and begin playback immediately (stopping any previous utterance).
    pub fn play_wav_bytes(&self, wav_bytes: Vec<u8>) -> EngineResult<()> {
        let (samples, sample_rate) = decode_wav_to_pcm16(&wav_bytes)?;
        let decoded = DecodedAudio {
            samples,
            sample_rate,
        };
        self.play_decoded(&decoded)
    }

    /// Play raw mono PCM16 samples directly.
    pub fn play_pcm16(&self, samples: Vec<i16>, sample_rate: u32) -> EngineResult<()> {
        let decoded = DecodedAudio {
            samples,
            sample_rate,
        };
        self.play_decoded(&decoded)
    }

    fn play_decoded(&self, decoded: &DecodedAudio) -> EngineResult<()> {
        let mut immediate_cb: Option<Arc<dyn Fn() + Send + Sync>> = None;

        if let Ok(mut guard) = self.inner.lock() {
            // Stop any existing active sink without firing its `on_done` callback.
            if let Some(prev) = guard.active.take()
                && let ActivePlayback::Rodio { sink, cancel_cb } = prev
            {
                cancel_cb.store(true, Ordering::Release);
                sink.stop();
            }

            let eff_vol = guard.effective_volume();
            let cb_clone = guard.on_finished.clone();

            if let Some(handle) = &self.stream_handle
                && let Ok(sink) = Sink::try_new(handle)
            {
                sink.set_volume(eff_vol);
                let cancel_flag = Arc::new(AtomicBool::new(false));
                let f32_samples = decoded.to_f32_vec();
                let rate = decoded.sample_rate.max(1);
                let buffer = SamplesBuffer::new(1, rate, f32_samples);
                let wrapped = CompletionNotifyingSource {
                    inner: buffer,
                    cancelled: cancel_flag.clone(),
                    fired: false,
                    on_done: cb_clone,
                };
                sink.append(wrapped);
                sink.play();
                guard.active = Some(ActivePlayback::Rodio {
                    sink,
                    cancel_cb: cancel_flag,
                });
            } else {
                let dur = decoded.duration();
                let already_done = dur.is_zero();
                if already_done {
                    immediate_cb = cb_clone;
                }
                guard.active = Some(ActivePlayback::Headless {
                    total_duration: dur,
                    accumulated: Duration::ZERO,
                    resumed_at: Some(Instant::now()),
                    paused: false,
                    notified_done: already_done,
                });
            }
        }

        if let Some(cb) = immediate_cb {
            cb();
        }
        Ok(())
    }

    /// Set playback volume (`0.0..=1.0`), updating any active `Sink` immediately if not muted.
    pub fn set_volume(&self, volume: f32) {
        let clamped = if volume.is_finite() {
            volume.clamp(0.0, 1.0)
        } else {
            1.0
        };
        if let Ok(mut guard) = self.inner.lock() {
            guard.pre_mute_volume = clamped;
            let eff = guard.effective_volume();
            if let Some(ActivePlayback::Rodio { sink, .. }) = &guard.active {
                sink.set_volume(eff);
            }
        }
    }

    /// Return the configured (pre-mute) volume in `0.0..=1.0`.
    pub fn volume(&self) -> f32 {
        self.inner
            .lock()
            .map(|g| g.pre_mute_volume)
            .unwrap_or(1.0)
    }

    /// Return the effective output gain (`0.0` while muted, else `volume()`).
    pub fn effective_volume(&self) -> f32 {
        self.inner
            .lock()
            .map(|g| g.effective_volume())
            .unwrap_or(1.0)
    }

    /// Mute or unmute live playback while preserving the pre-mute volume level.
    pub fn set_muted(&self, muted: bool) {
        if let Ok(mut guard) = self.inner.lock() {
            guard.muted = muted;
            let eff = guard.effective_volume();
            if let Some(ActivePlayback::Rodio { sink, .. }) = &guard.active {
                sink.set_volume(eff);
            }
        }
    }

    /// Return `true` if audio output is currently muted.
    pub fn is_muted(&self) -> bool {
        self.inner.lock().map(|g| g.muted).unwrap_or(false)
    }

    /// Pause active playback if currently playing.
    pub fn pause(&self) {
        if let Ok(mut guard) = self.inner.lock() {
            match &mut guard.active {
                Some(ActivePlayback::Rodio { sink, .. }) => {
                    if !sink.empty() {
                        sink.pause();
                    }
                }
                Some(ActivePlayback::Headless {
                    accumulated,
                    resumed_at,
                    paused,
                    total_duration,
                    ..
                }) => {
                    if !*paused {
                        if let Some(t0) = resumed_at.take() {
                            *accumulated += t0.elapsed();
                        }
                        if *accumulated < *total_duration {
                            *paused = true;
                        }
                    }
                }
                None => {}
            }
        }
    }

    /// Resume paused playback.
    pub fn resume(&self) {
        if let Ok(mut guard) = self.inner.lock() {
            match &mut guard.active {
                Some(ActivePlayback::Rodio { sink, .. }) => {
                    if !sink.empty() {
                        sink.play();
                    }
                }
                Some(ActivePlayback::Headless {
                    resumed_at,
                    paused,
                    accumulated,
                    total_duration,
                    ..
                }) => {
                    if *paused && *accumulated < *total_duration {
                        *paused = false;
                        *resumed_at = Some(Instant::now());
                    }
                }
                None => {}
            }
        }
    }

    /// Stop and clear active playback immediately.
    pub fn stop(&self) {
        if let Ok(mut guard) = self.inner.lock()
            && let Some(prev) = guard.active.take()
            && let ActivePlayback::Rodio { sink, cancel_cb } = prev
        {
            cancel_cb.store(true, Ordering::Release);
            sink.stop();
        }
    }

    /// Return `true` if an utterance is currently playing (not paused, stopped, or finished).
    pub fn is_playing(&self) -> bool {
        let mut pending_cb = None;
        let playing = if let Ok(mut guard) = self.inner.lock() {
            pending_cb = guard.check_headless_completion();
            match &guard.active {
                Some(ActivePlayback::Rodio { sink, .. }) => !sink.is_paused() && !sink.empty(),
                Some(ActivePlayback::Headless {
                    total_duration,
                    accumulated,
                    resumed_at,
                    paused,
                    ..
                }) => {
                    if *paused {
                        false
                    } else {
                        let live = resumed_at.map(|t| t.elapsed()).unwrap_or(Duration::ZERO);
                        (*accumulated + live) < *total_duration
                    }
                }
                None => false,
            }
        } else {
            false
        };

        if let Some(cb) = pending_cb {
            cb();
        }
        playing
    }

    /// Return `true` if an active utterance is currently paused before completion.
    pub fn is_paused(&self) -> bool {
        if let Ok(guard) = self.inner.lock() {
            match &guard.active {
                Some(ActivePlayback::Rodio { sink, .. }) => sink.is_paused() && !sink.empty(),
                Some(ActivePlayback::Headless { paused, .. }) => *paused,
                None => false,
            }
        } else {
            false
        }
    }

    /// Return `true` when a started utterance has reached natural end-of-stream (for sentence/chapter advance).
    pub fn is_finished(&self) -> bool {
        let mut pending_cb = None;
        let finished = if let Ok(mut guard) = self.inner.lock() {
            pending_cb = guard.check_headless_completion();
            match &guard.active {
                Some(ActivePlayback::Rodio { sink, .. }) => sink.empty(),
                Some(ActivePlayback::Headless {
                    total_duration,
                    accumulated,
                    resumed_at,
                    paused,
                    ..
                }) => {
                    if *paused {
                        false
                    } else {
                        let live = resumed_at.map(|t| t.elapsed()).unwrap_or(Duration::ZERO);
                        (*accumulated + live) >= *total_duration
                    }
                }
                None => false,
            }
        } else {
            false
        };

        if let Some(cb) = pending_cb {
            cb();
        }
        finished
    }
}

impl Drop for AudioPlayer {
    fn drop(&mut self) {
        self.stop();
        if let Some(tx) = self.shutdown_tx.take() {
            let _ = tx.send(());
        }
        if let Some(handle) = self.owner_thread.take() {
            let _ = handle.join();
        }
    }
}
