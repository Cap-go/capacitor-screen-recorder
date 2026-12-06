package ee.forgr.plugin.screenrecorder

import android.Manifest
import android.os.Build

object CapgoRuntimePermissions {
    fun required(recordAudio: Boolean, sdkInt: Int = Build.VERSION.SDK_INT): List<String> = buildList {
        if (sdkInt <= Build.VERSION_CODES.S_V2) {
            add(Manifest.permission.WRITE_EXTERNAL_STORAGE)
            add(Manifest.permission.READ_EXTERNAL_STORAGE)
        }
        if (recordAudio) {
            add(Manifest.permission.RECORD_AUDIO)
        }
    }
}