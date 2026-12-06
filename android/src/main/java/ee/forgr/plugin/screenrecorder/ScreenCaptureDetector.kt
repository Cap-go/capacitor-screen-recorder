package ee.forgr.plugin.screenrecorder

import android.content.Context
import android.os.Build
import android.view.WindowManager
import java.util.function.Consumer

class ScreenCaptureDetector(context: Context) {
    private val appContext = context.applicationContext
    @Volatile private var isCaptured = false
    private var registeredCallback: Consumer<Int>? = null

    fun isScreenCaptured(): Boolean = isCaptured

    fun start(onCapturedChanged: (Boolean) -> Unit) {
        if (!ScreenCaptureAvailability.supportsRecordingCallbacks() || registeredCallback != null) {
            return
        }
        register(onCapturedChanged)
    }

    fun stop() {
        if (!ScreenCaptureAvailability.supportsRecordingCallbacks()) {
            return
        }
        unregister()
    }

    private fun register(onCapturedChanged: (Boolean) -> Unit) {
        if (Build.VERSION.SDK_INT < ScreenCaptureAvailability.MIN_SDK) {
            return
        }
        val windowManager = appContext.getSystemService(WindowManager::class.java) ?: return
        val callback = Consumer<Int> { state ->
            update(state, onCapturedChanged)
        }
        try {
            val initialState = windowManager.addScreenRecordingCallback(appContext.mainExecutor, callback)
            registeredCallback = callback
            update(initialState, onCapturedChanged)
        } catch (_: SecurityException) {
            registeredCallback = null
        }
    }

    private fun update(state: Int, onCapturedChanged: (Boolean) -> Unit) {
        val captured = ScreenCaptureAvailability.isCapturedState(state)
        if (captured == isCaptured) {
            return
        }
        isCaptured = captured
        onCapturedChanged(captured)
    }

    private fun unregister() {
        val callback = registeredCallback ?: return
        if (Build.VERSION.SDK_INT >= ScreenCaptureAvailability.MIN_SDK) {
            appContext.getSystemService(WindowManager::class.java)?.removeScreenRecordingCallback(callback)
        }
        registeredCallback = null
        isCaptured = false
    }
}
