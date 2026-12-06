package ee.forgr.plugin.screenrecorder

import android.os.Build
import android.view.WindowManager

object ScreenCaptureAvailability {
    const val MIN_SDK = Build.VERSION_CODES.VANILLA_ICE_CREAM

    fun supportsRecordingCallbacks(sdkInt: Int = Build.VERSION.SDK_INT): Boolean {
        return sdkInt >= MIN_SDK
    }

    fun isCapturedState(state: Int): Boolean {
        return state == WindowManager.SCREEN_RECORDING_STATE_VISIBLE
    }
}
