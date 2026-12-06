package ee.forgr.plugin.screenrecorder

import android.os.Build

object RecordingServiceStartPolicy {
    fun shouldUseStartForegroundService(sdkInt: Int = Build.VERSION.SDK_INT): Boolean {
        return sdkInt >= Build.VERSION_CODES.O
    }

    // startForegroundService needs startForeground within seconds, so a start delay must not run first.
    fun shouldPromoteBeforeCountdown(startDelayMs: Long, sdkInt: Int = Build.VERSION.SDK_INT): Boolean {
        return startDelayMs > 0 && shouldUseStartForegroundService(sdkInt)
    }
}
