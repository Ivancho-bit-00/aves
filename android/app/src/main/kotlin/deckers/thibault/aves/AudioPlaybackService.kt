package deckers.thibault.aves

import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.support.v4.media.MediaMetadataCompat
import android.support.v4.media.session.MediaControllerCompat
import android.support.v4.media.session.PlaybackStateCompat
import androidx.core.app.NotificationChannelCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.ServiceCompat
import androidx.media.app.NotificationCompat.MediaStyle
import deckers.thibault.aves.channel.calls.MediaSessionHandler

// Foreground service to keep audio-only playback (e.g. podcast, audiobook) going
// while the app is in the background or the screen is off.
// The player stays in the Flutter engine: this service only keeps the process alive
// (foreground service + wake lock + audio focus) and shows the media notification
// bound to the existing media session, which forwards the commands to the player.
class AudioPlaybackService : Service() {
    private var mediaController: MediaControllerCompat? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var audioFocusRequest: AudioFocusRequest? = null
    private var hasAudioFocus = false
    private var resumeOnFocusGain = false
    private var fallbackTitle: String? = null

    private val controllerCallback = object : MediaControllerCompat.Callback() {
        override fun onPlaybackStateChanged(state: PlaybackStateCompat?) {
            onPlaybackStateUpdated(state)
        }

        override fun onMetadataChanged(metadata: MediaMetadataCompat?) {
            updateNotification()
        }

        override fun onSessionDestroyed() {
            stopSelf()
        }
    }

    private val audioFocusListener = AudioManager.OnAudioFocusChangeListener { focusChange ->
        when (focusChange) {
            AudioManager.AUDIOFOCUS_LOSS -> {
                resumeOnFocusGain = false
                mediaController?.transportControls?.pause()
            }

            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                resumeOnFocusGain = isPlaying()
                mediaController?.transportControls?.pause()
            }

            AudioManager.AUDIOFOCUS_GAIN -> {
                if (resumeOnFocusGain) {
                    resumeOnFocusGain = false
                    mediaController?.transportControls?.play()
                }
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        val channel = NotificationChannelCompat.Builder(CHANNEL_ID, NotificationManagerCompat.IMPORTANCE_LOW)
            .setName(getString(R.string.audio_playback_channel_name))
            .build()
        NotificationManagerCompat.from(this).createNotificationChannel(channel)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_TOGGLE_PLAY -> {
                // this service is not meant to run without being started from the app
                if (mediaController == null) stopSelf() else togglePlay()
            }
            else -> {
                intent?.getStringExtra(EXTRA_TITLE)?.let { fallbackTitle = it }
                startInForeground()
                attachMediaController()
                onPlaybackStateUpdated(mediaController?.playbackState)
            }
        }
        return START_NOT_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        mediaController?.unregisterCallback(controllerCallback)
        mediaController = null
        releaseWakeLock()
        abandonAudioFocus()
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }

    private fun startInForeground() {
        val notification = buildNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun attachMediaController() {
        if (mediaController != null) return
        val token = MediaSessionHandler.activeSession?.sessionToken ?: return
        mediaController = MediaControllerCompat(this, token).also {
            it.registerCallback(controllerCallback)
        }
    }

    private fun isPlaying() = mediaController?.playbackState?.state == PlaybackStateCompat.STATE_PLAYING

    private fun togglePlay() {
        val controls = mediaController?.transportControls ?: return
        if (isPlaying()) {
            controls.pause()
        } else {
            controls.play()
        }
    }

    private fun onPlaybackStateUpdated(state: PlaybackStateCompat?) {
        if (state?.state == PlaybackStateCompat.STATE_PLAYING) {
            requestAudioFocus()
            acquireWakeLock()
        } else {
            releaseWakeLock()
            if (!resumeOnFocusGain) {
                abandonAudioFocus()
            }
        }
        updateNotification()
    }

    // notification

    private fun updateNotification() {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.notify(NOTIFICATION_ID, buildNotification())
    }

    private fun buildNotification(): Notification {
        val playing = isPlaying()
        val title = mediaController?.metadata?.getString(MediaMetadataCompat.METADATA_KEY_TITLE)
            ?: fallbackTitle
            ?: getString(R.string.audio_playback_default_title)

        val contentIntent = packageManager.getLaunchIntentForPackage(packageName)?.let {
            PendingIntent.getActivity(this, 0, it, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        }
        val toggleIntent = PendingIntent.getService(
            this,
            1,
            Intent(this, AudioPlaybackService::class.java).setAction(ACTION_TOGGLE_PLAY),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )

        val style = MediaStyle().setShowActionsInCompactView(0)
        mediaController?.sessionToken?.let { style.setMediaSession(it) }

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification_audio)
            .setContentTitle(title)
            .setContentIntent(contentIntent)
            .setCategory(NotificationCompat.CATEGORY_TRANSPORT)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setShowWhen(false)
            .setOngoing(playing)
            .addAction(
                if (playing) R.drawable.ic_outline_pause_24 else R.drawable.ic_outline_play_arrow_24,
                getString(if (playing) R.string.audio_playback_action_pause else R.string.audio_playback_action_play),
                toggleIntent,
            )
            .setStyle(style)
            .build()
    }

    // wake lock

    private fun acquireWakeLock() {
        val lock = wakeLock ?: (getSystemService(Context.POWER_SERVICE) as PowerManager)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "aves:audio_playback")
            .also {
                it.setReferenceCounted(false)
                wakeLock = it
            }
        // acquiring again resets the timeout
        lock.acquire(WAKE_LOCK_TIMEOUT_MILLIS)
    }

    private fun releaseWakeLock() {
        wakeLock?.let {
            if (it.isHeld) it.release()
        }
    }

    // audio focus

    private fun requestAudioFocus() {
        if (hasAudioFocus) return
        val audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val result = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build()
                )
                .setOnAudioFocusChangeListener(audioFocusListener)
                .build()
            audioFocusRequest = request
            audioManager.requestAudioFocus(request)
        } else {
            @Suppress("DEPRECATION")
            audioManager.requestAudioFocus(audioFocusListener, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN)
        }
        hasAudioFocus = result == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
    }

    private fun abandonAudioFocus() {
        if (!hasAudioFocus) return
        val audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            audioFocusRequest?.let { audioManager.abandonAudioFocusRequest(it) }
            audioFocusRequest = null
        } else {
            @Suppress("DEPRECATION")
            audioManager.abandonAudioFocus(audioFocusListener)
        }
        hasAudioFocus = false
    }

    companion object {
        const val ACTION_TOGGLE_PLAY = "deckers.thibault.aves.action.AUDIO_PLAYBACK_TOGGLE_PLAY"
        const val EXTRA_TITLE = "title"

        private const val CHANNEL_ID = "audio_playback"
        private const val NOTIFICATION_ID = 2
        private const val WAKE_LOCK_TIMEOUT_MILLIS = 12 * 60 * 60 * 1000L
    }
}
