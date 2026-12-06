package ee.forgr.plugin.screenrecorder

import android.Manifest
import android.os.Build
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CapgoRuntimePermissionsTest {
    @Test
    fun required_onApi33_omitsLegacyStoragePermissions() {
        val permissions = CapgoRuntimePermissions.required(recordAudio = false, sdkInt = 33)
        assertFalse(permissions.contains(Manifest.permission.READ_EXTERNAL_STORAGE))
        assertFalse(permissions.contains(Manifest.permission.WRITE_EXTERNAL_STORAGE))
    }

    @Test
    fun required_onApi32_includesLegacyStoragePermissions() {
        val permissions = CapgoRuntimePermissions.required(recordAudio = false, sdkInt = 32)
        assertTrue(permissions.contains(Manifest.permission.READ_EXTERNAL_STORAGE))
        assertTrue(permissions.contains(Manifest.permission.WRITE_EXTERNAL_STORAGE))
    }

    @Test
    fun required_addsRecordAudioWhenRequested() {
        val permissions = CapgoRuntimePermissions.required(recordAudio = true, sdkInt = Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
        assertEquals(listOf(Manifest.permission.RECORD_AUDIO), permissions)
    }
}