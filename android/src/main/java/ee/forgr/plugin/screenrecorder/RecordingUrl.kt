package ee.forgr.plugin.screenrecorder

import android.net.Uri
import java.io.File

object RecordingUrl {
    @JvmStatic
    fun toJavaScriptUrl(path: String?): String {
        if (path.isNullOrEmpty()) {
            return ""
        }
        if (path.startsWith("content://")) {
            return path
        }
        return Uri.fromFile(File(path)).toString()
    }
}