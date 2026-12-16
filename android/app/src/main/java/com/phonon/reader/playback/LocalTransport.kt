package com.phonon.reader.playback

import android.annotation.SuppressLint
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Looper
import android.os.PowerManager
import androidx.annotation.OptIn
import androidx.core.content.ContextCompat
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.common.SimpleBasePlayer
import androidx.media3.common.util.UnstableApi
import com.google.common.util.concurrent.Futures

/** MediaSession sees the actual Oboe lifecycle. No silent placeholder audio. */
@OptIn(UnstableApi::class)
internal class LocalTransport(
    private val context: Context,
    private val controller: PlaybackController,
    private val select: (Boolean) -> Unit
) : SimpleBasePlayer(Looper.getMainLooper()) {
    private val manager = context.getSystemService(AudioManager::class.java)
    private val wake = context.getSystemService(PowerManager::class.java)
        .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Phonon:localSpeech")
    private var focused = false
    private val focus = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
        .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
        .setWillPauseWhenDucked(true)
        .setOnAudioFocusChangeListener { if (focused && it < 0) controller.pause() }
        .build()
    private val noisy = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (focused && intent.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) controller.pause()
        }
    }

    private var item: MediaItemData? = null
    private var ready = false
    val active get() = item != null
    val buffering get() = active && !ready

    private val commands = Player.Commands.Builder().addAll(
        Player.COMMAND_GET_CURRENT_MEDIA_ITEM, Player.COMMAND_GET_METADATA,
        Player.COMMAND_GET_TIMELINE, Player.COMMAND_PLAY_PAUSE,
        Player.COMMAND_STOP, Player.COMMAND_RELEASE
    ).build()

    override fun getState(): State = State.Builder()
        .setAvailableCommands(commands)
        .setPlaylist(listOfNotNull(item))
        .setPlayWhenReady(focused, Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST)
        .setPlaybackState(when {
            !active -> Player.STATE_IDLE
            ready -> Player.STATE_READY
            else -> Player.STATE_BUFFERING
        }).build()

    override fun handleSetPlayWhenReady(playWhenReady: Boolean) = Futures.immediateVoidFuture().also {
        if (playWhenReady) controller.resumeOrPlay() else controller.pause()
    }

    override fun handleStop() = Futures.immediateVoidFuture().also { controller.stop() }

    override fun handleRelease() = Futures.immediateVoidFuture()

    fun begin(id: String, metadata: MediaMetadata) {
        val wasActive = active
        ready = false
        item = MediaItemData.Builder(id)
            .setMediaItem(MediaItem.Builder().setMediaId(id).setMediaMetadata(metadata).build())
            .setMediaMetadata(metadata).build()
        if (!wasActive) select(true)
        resumeSpeech()
    }

    fun markReady() {
        ready = true
        invalidateState()
    }

    @SuppressLint("WakelockTimeout") // Scoped to active speech, released on pause, stop and service teardown.
    fun resumeSpeech() {
        if (!focused) {
            check(manager.requestAudioFocus(focus) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED) {
                "Audio focus unavailable. Try again when other audio stops."
            }
            focused = true
            ContextCompat.registerReceiver(context, noisy, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY),
                ContextCompat.RECEIVER_NOT_EXPORTED)
            wake.acquire()
        }
        invalidateState()
    }

    fun pauseSpeech() {
        if (!focused) return
        focused = false
        manager.abandonAudioFocusRequest(focus)
        runCatching { context.unregisterReceiver(noisy) }
        if (wake.isHeld) wake.release()
        invalidateState()
    }

    fun end() {
        if (!active) return
        item = null
        pauseSpeech()
        invalidateState()
        select(false)
    }
}
