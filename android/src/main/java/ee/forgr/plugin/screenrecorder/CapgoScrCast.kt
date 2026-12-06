package ee.forgr.plugin.screenrecorder

import android.Manifest
import android.app.Activity
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.os.Build
import android.os.Environment
import android.os.IBinder
import android.util.DisplayMetrics
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.result.ActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import androidx.localbroadcastmanager.content.LocalBroadcastManager
import dev.bmcreations.scrcast.config.Options
import dev.bmcreations.scrcast.internal.recorder.Action
import dev.bmcreations.scrcast.internal.recorder.EXTRA_ERROR
import dev.bmcreations.scrcast.internal.recorder.STATE_IDLE
import dev.bmcreations.scrcast.internal.recorder.STATE_RECORDING
import dev.bmcreations.scrcast.internal.recorder.notification.RecorderNotificationProvider
import ee.forgr.plugin.screenrecorder.service.CapgoRecorderService
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.GlobalScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class CapgoScrCast private constructor(
    private val activity: ComponentActivity,
    private val recordAudio: Boolean,
) {
    var options: Options = Options()
        private set

    private var fileExtension: String = "mp4"
    private var recordingSession: Intent? = null
    private var serviceBinder: CapgoRecorderService? = null
    private var outputFile: File? = null
    private var startListener: StartListener? = null
    private var stopRequested = false
    private var stopListener: StopListener? = null
    private var sessionGeneration = 0L

    private data class SessionCleanupSnapshot(
        val outputFile: File?,
        val stopServiceIntent: Intent?,
        val options: Options,
        val deleteEmptyOutput: Boolean,
    )

    /**
     * Invoked when a recording ends without {@link #stopRecording()} having been called.
     */
    var externalStopListener: ExternalStopListener? = null
    private var receiverRegistered = false

    private val metrics by lazy {
        DisplayMetrics().apply { activity.windowManager.defaultDisplay.getMetrics(this) }
    }

    private val dpi by lazy { metrics.density }

    private val notificationProvider by lazy {
        RecorderNotificationProvider(activity, options.notification)
    }

    private val broadcaster by lazy { LocalBroadcastManager.getInstance(activity) }

    private val connection = object : ServiceConnection {
        override fun onServiceConnected(className: ComponentName, service: IBinder) {
            val binder = service as CapgoRecorderService.LocalBinder
            serviceBinder = binder.service
            serviceBinder?.setNotificationProvider(notificationProvider)
        }

        override fun onServiceDisconnected(arg0: ComponentName) {
            serviceBinder = null
        }
    }

    private val recordingStateHandler = object : android.content.BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                STATE_RECORDING -> {
                    val broadcastGeneration =
                        intent?.getLongExtra(EXTRA_SESSION_GENERATION, -1L) ?: -1L
                    if (broadcastGeneration != sessionGeneration) {
                        return
                    }
                    if (stopRequested) {
                        startListener?.onFailed(
                            IllegalStateException("Recording stopped before it started"),
                        )
                        startListener = null
                        broadcaster.sendBroadcast(Intent(Action.Stop.name))
                        return
                    }
                    startListener?.onStarted()
                    startListener = null
                }
                STATE_IDLE -> {
                    val broadcastGeneration =
                        intent?.getLongExtra(EXTRA_SESSION_GENERATION, -1L) ?: -1L
                    if (broadcastGeneration != sessionGeneration) {
                        return
                    }
                    val startPending = startListener != null
                    val sessionActive = recordingSession != null
                    val error = intent.getSerializableExtra(EXTRA_ERROR) as? Throwable
                    if (error != null) {
                        startListener?.onFailed(error)
                    } else if (startPending) {
                        startListener?.onFailed(
                            IllegalStateException("Recording stopped before it started"),
                        )
                    }
                    val deleteEmptyOutput = startPending || error != null
                    val notifyExternalStop =
                        !startPending && sessionActive && !stopRequested
                    val pendingStop = if (stopRequested) stopListener else null
                    stopListener = null
                    val snapshot = detachSessionSnapshot(deleteEmptyOutput)
                    if (snapshot == null) {
                        if (pendingStop != null) {
                            settleStop(pendingStop, error, startPending, null)
                            stopRequested = false
                        }
                        return
                    }
                    GlobalScope.launch(Dispatchers.IO) {
                        val savedPath = finalizeSessionCleanup(snapshot)
                        withContext(Dispatchers.Main) {
                            try {
                                if (pendingStop != null) {
                                    settleStop(pendingStop, error, startPending, savedPath)
                                } else if (notifyExternalStop) {
                                    externalStopListener?.onExternalStop(
                                        savedPath,
                                        error?.message,
                                    )
                                }
                                stopRequested = false
                            } finally {
                                CapgoRecordingCoordinator.release()
                            }
                        }
                    }
                }
            }
        }
    }

    private val requestRuntimePermissions = activity.registerForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions(),
    ) { _ ->
        if (startListener == null || stopRequested) {
            abandonCanceledPendingStart()
            return@registerForActivityResult
        }
        if (requiredRuntimePermissions().all { isPermissionGranted(it) }) {
            startProjection.launch(Unit)
        } else {
            notifyStartFailed(SecurityException("Required permissions were not granted"))
        }
    }

    private val startProjection = activity.registerForActivityResult(CapgoRecordScreen()) { result ->
        if (startListener == null || stopRequested) {
            abandonCanceledPendingStart()
            return@registerForActivityResult
        }
        if (result.resultCode != Activity.RESULT_OK) {
            notifyStartFailed(IllegalStateException("Screen capture permission denied"))
            return@registerForActivityResult
        }
        val file = resolveOutputFile()
        if (file == null) {
            notifyStartFailed(IllegalStateException("Could not resolve screen recording output file"))
            return@registerForActivityResult
        }
        startService(result, file)
    }

    fun updateOptions(options: Options) {
        this.options = applySdkStoragePolicy(options)
    }

    fun updateVideoFormat(format: String?) {
        val resolved = VideoFormatResolver.resolve(format)
        fileExtension = resolved.extension
        options = applySdkStoragePolicy(
            options.copy(storage = options.storage.copy(outputFormat = resolved.outputFormat)),
        )
    }

    fun record(listener: StartListener): Boolean {
        if (!CapgoRecordingCoordinator.tryAcquire()) {
            return false
        }
        startListener = listener
        val missing = requiredRuntimePermissions().filterNot { isPermissionGranted(it) }
        if (missing.isEmpty()) {
            startProjection.launch(Unit)
        } else {
            requestRuntimePermissions.launch(missing.toTypedArray())
        }
        return true
    }

    private fun requiredRuntimePermissions(): List<String> {
        return CapgoRuntimePermissions.required(recordAudio = recordAudio)
    }

    private fun applySdkStoragePolicy(options: Options): Options {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            return options
        }
        val appMoviesDir =
            activity.getExternalFilesDir(Environment.DIRECTORY_MOVIES) ?: activity.filesDir
        return options.copy(storage = options.storage.copy(directory = appMoviesDir))
    }

    private fun isPermissionGranted(permission: String): Boolean {
        return ContextCompat.checkSelfPermission(activity, permission) == PackageManager.PERMISSION_GRANTED
    }

    private fun notifyStartFailed(error: Throwable) {
        startListener?.onFailed(error)
        startListener = null
        CapgoRecordingCoordinator.release()
    }

    /**
     * Requests a stop. Returns false, without invoking [listener], when another stop
     * is already in progress; the caller must reject its own request in that case.
     */
    fun stopRecording(listener: StopListener? = null): Boolean {
        if (listener != null && (stopListener != null || stopRequested)) {
            return false
        }
        stopListener = listener
        stopRequested = true
        if (recordingSession == null && startListener != null) {
            abandonCanceledPendingStart()
            listener?.onFailed(IllegalStateException("Recording stopped before it started"))
            stopListener = null
            return true
        }
        if (recordingSession == null) {
            listener?.onStopped(null)
            stopListener = null
            stopRequested = false
            return true
        }
        broadcaster.sendBroadcast(Intent(Action.Stop.name))
        return true
    }

    private fun settleStop(
        listener: StopListener,
        error: Throwable?,
        startPending: Boolean,
        savedPath: String?,
    ) {
        when {
            error != null -> listener.onFailed(error)
            startPending ->
                listener.onFailed(IllegalStateException("Recording stopped before it started"))
            else -> listener.onStopped(savedPath)
        }
    }

    private fun abandonCanceledPendingStart() {
        if (startListener == null) {
            stopRequested = false
            return
        }
        notifyStartFailed(IllegalStateException("Recording stopped before it started"))
        stopRequested = false
    }

    private fun resolveOutputFile(): File? {
        val dir = options.storage.mediaStorageLocation ?: return null
        return File("${dir.path}${File.separator}${options.storage.fileNameFormatter()}.$fileExtension")
    }

    private fun startService(result: ActivityResult, file: File) {
        if (startListener == null || stopRequested) {
            abandonCanceledPendingStart()
            return
        }
        sessionGeneration += 1
        outputFile = file
        val displayRotation = activity.windowManager.defaultDisplay.rotation
        val (windowWidth, windowHeight) = RecordingWindowMetrics.currentSize(activity)
        val sessionOptions = VideoSizeResolver.applyTo(options, windowWidth, windowHeight)
        val session = Intent(activity, CapgoRecorderService::class.java).apply {
            putExtra("code", result.resultCode)
            putExtra("data", result.data)
            putExtra("options", sessionOptions)
            putExtra("outputFile", file.absolutePath)
            putExtra("dpi", dpi)
            putExtra("rotation", displayRotation)
            putExtra("recordAudio", recordAudio)
            putExtra(EXTRA_SESSION_GENERATION, sessionGeneration)
        }
        recordingSession = session

        try {
            broadcaster.registerReceiver(
                recordingStateHandler,
                IntentFilter().apply {
                    addAction(STATE_IDLE)
                    addAction(STATE_RECORDING)
                },
            )
            receiverRegistered = true
            activity.bindService(session, connection, Context.BIND_AUTO_CREATE)
            if (RecordingServiceStartPolicy.shouldUseStartForegroundService()) {
                ContextCompat.startForegroundService(activity, session)
            } else {
                activity.startService(session)
            }
        } catch (error: Exception) {
            Log.e("CapgoScreenRecorder", "Failed to start screen recording service", error)
            rollbackFailedStart(error)
        }
    }

    private fun rollbackFailedStart(error: Throwable) {
        unregisterRecordingReceiver()
        recordingSession = null
        outputFile = null
        stopRequested = false
        notifyStartFailed(error)
    }

    private fun unregisterRecordingReceiver() {
        if (!receiverRegistered) {
            return
        }
        try {
            broadcaster.unregisterReceiver(recordingStateHandler)
        } catch (ignored: Exception) {
            Log.d("CapgoScreenRecorder", "Receiver already unregistered", ignored)
        }
        receiverRegistered = false
    }

    private fun detachSessionSnapshot(deleteEmptyOutput: Boolean): SessionCleanupSnapshot? {
        if (!receiverRegistered && recordingSession == null && outputFile == null) {
            return null
        }
        unregisterRecordingReceiver()
        try {
            activity.unbindService(connection)
        } catch (ignored: Exception) {
            Log.d("CapgoScreenRecorder", "Service already unbound", ignored)
        }
        val snapshot = SessionCleanupSnapshot(
            outputFile = outputFile,
            stopServiceIntent = recordingSession,
            options = options,
            deleteEmptyOutput = deleteEmptyOutput,
        )
        startListener = null
        recordingSession = null
        outputFile = null
        return snapshot
    }

    private fun finalizeSessionCleanup(snapshot: SessionCleanupSnapshot): String? {
        snapshot.stopServiceIntent?.let { activity.stopService(it) }

        val savedPath = snapshot.outputFile?.absolutePath
        val deliverablePath = savedPath?.let { path ->
            val file = File(path)
            if (file.isFile && file.length() > 0L) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    val uri = try {
                        RecordingMediaStore.publishRecording(
                            activity,
                            file,
                            snapshot.options.storage.directoryName,
                        )
                    } catch (error: Exception) {
                        Log.e("CapgoScreenRecorder", "Failed to publish recording via MediaStore", error)
                        null
                    }
                    if (uri != null) {
                        Log.i("CapgoScreenRecorder", "Published recording via MediaStore: $uri")
                        uri.toString()
                    } else {
                        Log.w(
                            "CapgoScreenRecorder",
                            "MediaStore publish failed; returning app-local path for caller access",
                        )
                        path
                    }
                } else {
                    MediaScannerConnection.scanFile(activity, arrayOf(path), null) { scanPath, uri ->
                        Log.i("CapgoScreenRecorder", "Saved recording: $scanPath uri=$uri")
                    }
                    path
                }
            } else {
                if (snapshot.deleteEmptyOutput && file.exists()) {
                    runCatching { file.delete() }
                }
                null
            }
        }
        return deliverablePath
    }

    interface StartListener {
        fun onStarted()
        fun onFailed(error: Throwable)
    }

    /**
     * Settled once per [stopRecording] call after the session was finalized.
     * `path` is a `content://` MediaStore URI on API 33+ when publication succeeded,
     * otherwise an absolute file path, or null when no recording file exists.
     */
    interface StopListener {
        fun onStopped(path: String?)
        fun onFailed(error: Throwable)
    }

    fun interface ExternalStopListener {
        fun onExternalStop(path: String?, error: String?)
    }

    companion object {
        const val EXTRA_SESSION_GENERATION = "capgoSessionGeneration"

        @JvmStatic
        fun use(activity: ComponentActivity, recordAudio: Boolean): CapgoScrCast {
            return CapgoScrCast(activity, recordAudio)
        }
    }
}
