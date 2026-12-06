package ee.forgr.plugin.screenrecorder.service

import android.Manifest
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.MediaRecorder
import android.media.MediaRecorder.*
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Binder
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.util.Log
import androidx.localbroadcastmanager.content.LocalBroadcastManager
import dev.bmcreations.scrcast.config.Options
import dev.bmcreations.scrcast.internal.extensions.countdown
import dev.bmcreations.scrcast.internal.recorder.*
import dev.bmcreations.scrcast.internal.recorder.notification.RecorderNotificationProvider
import dev.bmcreations.scrcast.internal.recorder.service.orientations
import dev.bmcreations.scrcast.recorder.*
import dev.bmcreations.scrcast.recorder.notification.NotificationProvider
import androidx.core.content.ContextCompat
import ee.forgr.plugin.screenrecorder.CapgoScrCast
import ee.forgr.plugin.screenrecorder.MediaRecorderPrepare
import ee.forgr.plugin.screenrecorder.RecordingServiceStartPolicy
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.GlobalScope
import kotlinx.coroutines.launch
import java.io.File
import java.io.IOException

private const val AUDIO_SAMPLE_RATE = 44_100
private const val AUDIO_BIT_RATE = 128_000

class CapgoRecorderService : Service() {

    private val projectionManager: MediaProjectionManager by lazy {
        getSystemService(MediaProjectionManager::class.java)
    }

    private val broadcaster by lazy {
        LocalBroadcastManager.getInstance(this)
    }

    private val binder = LocalBinder()

    private var notificationProvider: NotificationProvider? = null

    private val pauseResumeHandler = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                ACTION_PAUSE -> pause()
                ACTION_RESUME -> resume()
                ACTION_STOP -> stopRecording()
            }
        }
    }
    private val screenHandler = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                Intent.ACTION_SCREEN_OFF -> {
                    Log.d("scrcast", "stopping recording with screen off per request")
                    if (state == RecordingState.Recording) {
                        stopRecording()
                    }
                }
            }
        }
    }

    private var sessionGeneration: Long = 0L

    private var state: RecordingState = RecordingState.Idle()
        set(value) {
            field = value
            broadcaster.sendBroadcast(Intent(value.stateString()).apply {
                putExtra(CapgoScrCast.EXTRA_SESSION_GENERATION, sessionGeneration)
                if (value is RecordingState.Delay) {
                    putExtra(EXTRA_DELAY_REMAINING, value.remainingSeconds)
                } else if (value is RecordingState.Idle) {
                    putExtra(EXTRA_ERROR, value.error)
                }
            })
        }

    private var options: Options = Options()
    private lateinit var outputFile: String
    private var rotation = 0
    private val orientation by lazy {
        orientations.get(rotation + 90)
    }
    private var dpi: Float = 0f

    private var requestCode: Int = -1
    private var requestData: Intent = Intent()
    private var recordAudio: Boolean = false

    private var mediaProjection: MediaProjection? = null
    private var mediaProjectionCallback = MediaProjectionCallback()

    private var _virtualDisplay: VirtualDisplay? = null
    private val virtualDisplay: VirtualDisplay?
        get() {
            if (_virtualDisplay == null) {
                _virtualDisplay = mediaProjection?.createVirtualDisplay(
                    "SrcCast",
                    options.video.width,
                    options.video.height,
                    dpi.toInt(),
                    DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                    mediaRecorder?.surface,
                    null,
                    null
                )
            }
            return _virtualDisplay
        }

    private var mediaRecorder: MediaRecorder? = null
    private var recordingStarted = false
    private var prepareInProgress = false

    private fun createMediaRecorder(): MediaRecorder {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            MediaRecorder(this)
        } else {
            @Suppress("DEPRECATION")
            MediaRecorder()
        }
    }

    private fun createRecorder(): Boolean {
        Log.d("scrcast", "createRecorder()")
        mediaRecorder = createMediaRecorder().apply {
            if (recordAudio) {
                setAudioSource(AudioSource.MIC)
            }
            setVideoSource(VideoSource.SURFACE)
            setOutputFormat(options.storage.outputFormat)
            if (recordAudio) {
                setAudioEncoder(AudioEncoder.AAC)
                // Without these MediaRecorder falls back to 8 kHz low bitrate AAC, which sounds
                // muffled and crackly. 44.1 kHz is the one capture rate every device supports.
                setAudioSamplingRate(AUDIO_SAMPLE_RATE)
                setAudioEncodingBitRate(AUDIO_BIT_RATE)
                setAudioChannels(1)
            }
            setOutputFile(outputFile)
            with(options.video) {
                setVideoSize(width, height)
                setVideoEncoder(videoEncoder)
                setVideoEncodingBitRate(bitrate)
                setVideoFrameRate(frameRate)
                if (maxLengthSecs > 0) {
                    setMaxDuration(maxLengthSecs * 1000)
                }
            }
            with(options.storage) {
                if (maxSizeMB > 0) {
                    setMaxFileSize((maxSizeMB * (1024 * 1024)).toLong())
                }
            }
            setOnInfoListener { _, what, _ ->
                when (what) {
                    MEDIA_RECORDER_INFO_MAX_DURATION_REACHED -> {
                        Log.d(
                            "scrcast",
                            "max duration of ${options.video.maxLengthSecs} seconds reached. Stopping reconrding..."
                        )
                        stopRecording()
                    }
                    MEDIA_RECORDER_INFO_MAX_FILESIZE_APPROACHING -> Log.d(
                        "scrcast",
                        "Approaching max file size of ${options.storage.maxSizeMB}MB"
                    )
                    MEDIA_RECORDER_INFO_MAX_FILESIZE_REACHED -> {
                        Log.d(
                            "scrcast",
                            "max file size of ${options.storage.maxSizeMB}MB reached. Stopping reconrding..."
                        )
                        stopRecording()
                    }

                }
            }
            setOrientationHint(orientation)
        }

        val prepareError = MediaRecorderPrepare.tryPrepare(mediaRecorder)
        if (prepareError != null) {
            Log.e("scrcast", "MediaRecorder prepare failed", prepareError)
            releaseRecorder()
            return false
        }
        return true
    }

    private fun releaseRecorder() {
        runCatching {
            mediaRecorder?.reset()
            mediaRecorder?.release()
        }
        mediaRecorder = null
    }

    fun setNotificationProvider(provider: NotificationProvider) {
        notificationProvider = provider
    }

    private fun ensureNotificationProvider(): NotificationProvider {
        val existing = notificationProvider
        if (existing != null) {
            return existing
        }
        val created = RecorderNotificationProvider(this, options.notification)
        notificationProvider = created
        return created
    }

    private fun isRecordAudioGranted(): Boolean {
        return ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.RECORD_AUDIO,
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun isMicrophoneServiceTypeAllowed(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            return true
        }
        return ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.FOREGROUND_SERVICE_MICROPHONE,
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun foregroundServiceTypes(): Int {
        var types = ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
        if (recordAudio && isRecordAudioGranted()) {
            // API 34+ throws SecurityException from startForeground when the microphone type is
            // requested without FOREGROUND_SERVICE_MICROPHONE, which crashed recordAudio.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE && isMicrophoneServiceTypeAllowed()) {
                types = types or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            }
        }
        return types
    }

    private fun startForegroundRecording(notification: android.app.Notification) {
        val provider = ensureNotificationProvider()
        val notificationId = provider.getNotificationId()
        when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE -> {
                startForeground(notificationId, notification, foregroundServiceTypes())
            }
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q -> {
                if (recordAudio && isRecordAudioGranted()) {
                    @Suppress("DEPRECATION")
                    startForeground(notificationId, notification)
                } else {
                    startForeground(
                        notificationId,
                        notification,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION,
                    )
                }
            }
            else -> {
                @Suppress("DEPRECATION")
                startForeground(notificationId, notification)
            }
        }
    }

    private fun pause() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            if (state.isRecording) {
                mediaRecorder?.pause()
            }
            state = RecordingState.Paused

            ensureNotificationProvider().update(state)
        }
    }

    private fun resume() {
        when (state) {
            is RecordingState.Idle -> startRecording()
            RecordingState.Paused -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                    mediaRecorder?.resume()
                    state = RecordingState.Recording
                    ensureNotificationProvider().update(state)
                }
            }
            else -> Unit
        }
    }

    private fun startRecording(code: Int = requestCode, data: Intent = requestData) {
        requestCode = code
        requestData = data

        if (options.startDelayMs > 0) {
            if (RecordingServiceStartPolicy.shouldPromoteBeforeCountdown(options.startDelayMs)) {
                startForegroundRecording(ensureNotificationProvider().get(state))
            }
            options.startDelayMs.countdown(
                repeatMillis = 1_000,
                onTick = { state = RecordingState.Delay((it / 1000).toInt() + 1) },
                after = { recordInternal(code, data) }
            )
        } else {
            recordInternal(code, data)
        }
    }

    private fun recordInternal(code: Int, data: Intent) {
        GlobalScope.launch(Dispatchers.Main) {
            prepareInProgress = true
            startForegroundRecording(ensureNotificationProvider().get(state))
            mediaProjection = projectionManager.getMediaProjection(code, data)

            if (options.stopOnScreenOff) {
                with(IntentFilter(Intent.ACTION_SCREEN_OFF)) {
                    registerReceiver(screenHandler, this)
                }
            }

            with(IntentFilter(ACTION_PAUSE).apply {
                addAction(ACTION_RESUME)
                addAction(ACTION_STOP)
            }) {
                broadcaster.registerReceiver(pauseResumeHandler, this)
            }

            mediaProjection?.registerCallback(mediaProjectionCallback, Handler())
            if (!createRecorder()) {
                prepareInProgress = false
                stopRecording(IOException("MediaRecorder prepare failed"))
                return@launch
            }
            virtualDisplay // touch
            try {
                mediaRecorder?.start()
                recordingStarted = true
                state = RecordingState.Recording
                ensureNotificationProvider().update(state)
            } catch (e: Exception) {
                stopRecording(e)
            } finally {
                prepareInProgress = false
            }
        }
    }

    private fun stopRecording(error: Throwable? = null) {
        finalizeRecorder()
        mediaProjection?.stop()
        mediaProjection = null
        state = RecordingState.Idle(error)
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun finalizeRecorder() {
        mediaProjection?.unregisterCallback(mediaProjectionCallback)
        _virtualDisplay?.release()
        _virtualDisplay = null
        runCatching {
            mediaRecorder?.stop()
        }
        releaseRecorder()
        recordingStarted = false
        prepareInProgress = false
    }

    private fun cleanupProjection() {
        finalizeRecorder()
        mediaProjection = null
    }

    private inner class MediaProjectionCallback : MediaProjection.Callback() {
        override fun onStop() {
            Log.d("scrcast", "projection on stop")
            val hadStarted = recordingStarted
            val preparing = prepareInProgress
            cleanupProjection()
            when {
                state is RecordingState.Idle && (state as RecordingState.Idle).error != null -> {
                    // stopRecording() already published Idle with an error.
                }
                state is RecordingState.Idle && hadStarted -> {
                    // stopRecording() already published Idle for an active recording.
                }
                !hadStarted || preparing -> {
                    state = RecordingState.Idle(
                        IllegalStateException("Recording stopped before it started"),
                    )
                    stopForeground(true)
                }
                else -> {
                    state = RecordingState.Idle()
                    stopForeground(true)
                }
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        intent?.let {
            options = it.getParcelableExtra("options") ?: Options()
            rotation = it.getIntExtra("rotation", 0)
            dpi = it.getFloatExtra("dpi", 0f)
            outputFile = it.getStringExtra("outputFile") ?: ""
            recordAudio = it.getBooleanExtra("recordAudio", false)
            sessionGeneration = it.getLongExtra(CapgoScrCast.EXTRA_SESSION_GENERATION, 0L)
            notificationProvider = null

            startRecording(
                code = it.getIntExtra("code", -1),
                data = it.getParcelableExtra("data") ?: Intent()
            )
        }

        return START_NOT_STICKY
    }

    override fun onDestroy() {
        Log.d("scrcast", "onDestroy: service")
        stopRecording()
        if (options.stopOnScreenOff) {
            unregisterReceiver(screenHandler)
        }
        try {
            broadcaster.unregisterReceiver(pauseResumeHandler)
        } catch (swallow: Exception) {
            Log.d("CapgoScreenRecorder", "Receiver already unregistered", swallow)
        }

        super.onDestroy()
    }

    override fun onBind(p0: Intent?): IBinder? = binder

    // Class used for the client Binder.
    inner class LocalBinder : Binder() {
        // Return this instance of MyService so clients can call public methods
        val service: CapgoRecorderService
            get() = this@CapgoRecorderService
    }
}
