package ee.forgr.plugin.screenrecorder

import org.junit.Assert.assertEquals
import org.junit.Test

class RecordingUrlTest {
    @Test
    fun toJavaScriptUrl_preservesContentUri() {
        val uri = "content://media/external/video/media/42"
        assertEquals(uri, RecordingUrl.toJavaScriptUrl(uri))
    }

    @Test
    fun toJavaScriptUrl_returnsEmptyForBlankPath() {
        assertEquals("", RecordingUrl.toJavaScriptUrl(null))
        assertEquals("", RecordingUrl.toJavaScriptUrl(""))
    }
}