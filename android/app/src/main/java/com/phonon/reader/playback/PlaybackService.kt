package com.phonon.reader.playback

import android.app.PendingIntent
import android.content.Intent
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.ForwardingPlayer
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import com.phonon.reader.MainActivity
import com.phonon.reader.PhononReaderApp

/**
 * Foreground MediaSessionService so narration continues smoothly with screen off,
 * on lock screen, via Galaxy Buds / Bluetooth media keys, and in One UI media controls.
 */
@OptIn(UnstableApi::class)
class PlaybackService : MediaSessionService() {

    private var mediaSession: MediaSession? = null
    private var localPlayer: LocalTransport? = null
    private var exoPlayer: ExoPlayer? = null

    override fun onCreate() {
        super.onCreate()
        val audioAttributes = AudioAttributes.Builder()
            .setUsage(C.USAGE_MEDIA)
            .setContentType(C.AUDIO_CONTENT_TYPE_SPEECH)
            .build()

        val player = ExoPlayer.Builder(this)
            .setAudioAttributes(audioAttributes, true)
            .setHandleAudioBecomingNoisy(true)
            .setWakeMode(C.WAKE_MODE_NETWORK)
            .build()
        exoPlayer = player

        val app = application as PhononReaderApp
        val controller = app.playbackController

        // Override sentence transport for both players. A single current item
        // otherwise makes Media3 suppress Next/Previous at playlist boundaries.
        fun transport(delegate: Player) = object : ForwardingPlayer(delegate) {
            override fun getAvailableCommands(): Player.Commands {
                return super.getAvailableCommands().buildUpon()
                    .add(Player.COMMAND_SEEK_TO_NEXT)
                    .add(Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM)
                    .add(Player.COMMAND_SEEK_TO_PREVIOUS)
                    .add(Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM)
                    .build()
            }

            override fun isCommandAvailable(command: Int): Boolean {
                return when (command) {
                    Player.COMMAND_SEEK_TO_NEXT,
                    Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM,
                    Player.COMMAND_SEEK_TO_PREVIOUS,
                    Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM -> true
                    else -> super.isCommandAvailable(command)
                }
            }

            override fun stop() = controller.stop()

            override fun setPlayWhenReady(playWhenReady: Boolean) {
                if (playWhenReady) play() else pause()
            }

            override fun play() {
                controller.resumeOrPlay()
            }

            override fun pause() {
                controller.pause()
            }

            override fun seekToNext() {
                controller.nextSentence()
            }

            override fun seekToNextMediaItem() {
                controller.nextSentence()
            }

            override fun seekToPrevious() {
                controller.previousSentence()
            }

            override fun seekToPreviousMediaItem() {
                controller.previousSentence()
            }
        }

        val sessionActivityIntent = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            },
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )

        val remote = transport(player)
        lateinit var local: Player
        val native = LocalTransport(this, controller) { enabled ->
            mediaSession?.player = if (enabled) local else remote
        }
        localPlayer = native
        local = transport(native)
        mediaSession = MediaSession.Builder(this, remote)
            .setSessionActivity(sessionActivityIntent)
            .build()

        controller.attachPlayer(player, native)
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? = mediaSession

    override fun onTaskRemoved(rootIntent: Intent?) {
        val player = mediaSession?.player
        if (player == null || !player.playWhenReady) {
            stopSelf()
        }
    }

    override fun onDestroy() {
        val app = application as? PhononReaderApp
        app?.playbackController?.detachPlayer()
        mediaSession?.run {
            release()
            mediaSession = null
        }
        localPlayer?.release()
        localPlayer = null
        exoPlayer?.run {
            release()
            exoPlayer = null
        }
        super.onDestroy()
    }
}
