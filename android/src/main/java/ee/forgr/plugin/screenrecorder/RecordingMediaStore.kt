package ee.forgr.plugin.screenrecorder

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import java.io.File

object RecordingMediaStore {
    fun publishRecording(context: Context, sourceFile: File, directoryName: String): Uri? {
        if (!sourceFile.isFile || sourceFile.length() <= 0L) {
            return null
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            return null
        }

        val resolver = context.contentResolver
        val collection = MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        val values = ContentValues().apply {
            put(MediaStore.Video.Media.DISPLAY_NAME, sourceFile.name)
            put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
            put(
                MediaStore.Video.Media.RELATIVE_PATH,
                "${Environment.DIRECTORY_MOVIES}/$directoryName",
            )
            put(MediaStore.Video.Media.IS_PENDING, 1)
        }

        val itemUri = resolver.insert(collection, values) ?: return null
        try {
            val outputStream = resolver.openOutputStream(itemUri)
            if (outputStream == null) {
                resolver.delete(itemUri, null, null)
                return null
            }
            outputStream.use { output ->
                sourceFile.inputStream().use { input ->
                    input.copyTo(output)
                }
            }

            val published = ContentValues().apply {
                put(MediaStore.Video.Media.IS_PENDING, 0)
            }
            val updatedRows = resolver.update(itemUri, published, null, null)
            if (updatedRows != 1) {
                resolver.delete(itemUri, null, null)
                return null
            }
            runCatching { sourceFile.delete() }
            return itemUri
        } catch (error: Exception) {
            resolver.delete(itemUri, null, null)
            return null
        }
    }
}