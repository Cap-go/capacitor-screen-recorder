package ee.forgr.plugin.screenrecorder

import android.os.Build
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RecordingServiceStartPolicyTest {
    @Test
    fun shouldUseStartForegroundService_fromOreo() {
        assertTrue(RecordingServiceStartPolicy.shouldUseStartForegroundService(Build.VERSION_CODES.O))
        assertTrue(RecordingServiceStartPolicy.shouldUseStartForegroundService(Build.VERSION_CODES.O + 1))
    }

    @Test
    fun shouldUseStartForegroundService_falseBeforeOreo() {
        assertFalse(RecordingServiceStartPolicy.shouldUseStartForegroundService(Build.VERSION_CODES.N))
    }

    @Test
    fun shouldPromoteBeforeCountdown_whenDelayedOnOreoAndAbove() {
        assertTrue(RecordingServiceStartPolicy.shouldPromoteBeforeCountdown(10_000L, Build.VERSION_CODES.O))
        assertTrue(RecordingServiceStartPolicy.shouldPromoteBeforeCountdown(1L, Build.VERSION_CODES.UPSIDE_DOWN_CAKE))
    }

    @Test
    fun shouldPromoteBeforeCountdown_falseWithoutDelayOrBeforeOreo() {
        assertFalse(RecordingServiceStartPolicy.shouldPromoteBeforeCountdown(0L, Build.VERSION_CODES.UPSIDE_DOWN_CAKE))
        assertFalse(RecordingServiceStartPolicy.shouldPromoteBeforeCountdown(10_000L, Build.VERSION_CODES.N))
    }
}
