package com.notel.notel.playground.flutter

import android.content.ContentValues
import android.content.Context
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean

private const val MAX_RUN_SHARE_PNG_BYTES = 8 * 1024 * 1024
private const val MAX_RUN_SHARE_EDGE = 4096
private val pngSignature = byteArrayOf(
    0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A
)

internal fun isRunSharePng(bytes: ByteArray): Boolean {
    if (bytes.size !in 45..MAX_RUN_SHARE_PNG_BYTES ||
        !pngSignature.indices.all { bytes[it] == pngSignature[it] }
    ) return false
    fun uint(offset: Int): Long =
        (0 until 4).fold(0L) { acc, n -> (acc shl 8) or (bytes[offset + n].toLong() and 255L) }

    // Check IHDR, bounded dimensions, a data chunk, and terminating IEND.
    // No re-encoding: transparent pixels remain transparent in the gallery.
    val ihdr = 0x49484452L
    val idat = 0x49444154L
    val iend = 0x49454E44L
    if (uint(8) != 13L || uint(12) != ihdr ||
        uint(16) !in 1L..MAX_RUN_SHARE_EDGE.toLong() ||
        uint(20) !in 1L..MAX_RUN_SHARE_EDGE.toLong()
    ) return false
    var pos = 33
    var sawImage = false
    // Independent chunk count bound prevents millions of zero-length chunks.
    repeat(8192) {
        if (pos + 12 > bytes.size) return false
        val length = uint(pos)
        if (length > bytes.size - pos - 12) return false
        val type = uint(pos + 4)
        val next = pos + length.toInt() + 12
        if (type == idat && length > 0) sawImage = true
        if (type == iend) return length == 0L && sawImage && next == bytes.size
        pos = next
    }
    return false
}

/// Explicit gallery save only. This channel does not exist in the background
/// engine, does not request storage permissions, and never uploads the PNG.
internal fun installRunShareImageChannel(messenger: BinaryMessenger, context: Context) {
    val saving = AtomicBoolean(false)
    val main = Handler(Looper.getMainLooper())
    MethodChannel(messenger, "tabs/run_share").setMethodCallHandler { call, result ->
        if (call.method == "supportsSavePng") {
            result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q)
            return@setMethodCallHandler
        }
        if (call.method != "savePng") {
            result.notImplemented()
            return@setMethodCallHandler
        }
        val bytes = (call.arguments as? Map<*, *>)?.get("bytes") as? ByteArray
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q ||
            bytes == null || bytes.size !in 45..MAX_RUN_SHARE_PNG_BYTES ||
            !saving.compareAndSet(false, true)
        ) {
            result.success(false)
            return@setMethodCallHandler
        }
        Thread {
            var saved = false
            try {
                saved = isRunSharePng(bytes) && saveRunShareImage(context, bytes)
            } finally {
                saving.set(false)
                main.post { result.success(saved) }
            }
        }.start()
    }
}

@android.annotation.TargetApi(29)
private fun saveRunShareImage(context: Context, bytes: ByteArray): Boolean {
    val resolver = context.contentResolver
    val values = ContentValues().apply {
        put(MediaStore.Images.Media.DISPLAY_NAME, "Tabs-run-${UUID.randomUUID()}.png")
        put(MediaStore.Images.Media.MIME_TYPE, "image/png")
        put(MediaStore.Images.Media.RELATIVE_PATH, "${Environment.DIRECTORY_PICTURES}/Tabs")
        put(MediaStore.Images.Media.IS_PENDING, 1)
    }
    val uri = try {
        val photos = MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        resolver.insert(photos, values)
    } catch (_: Exception) {
        null
    } ?: return false
    var complete = false
    try {
        resolver.openOutputStream(uri, "w")?.use { it.write(bytes) } ?: return false
        val ready = ContentValues().apply { put(MediaStore.Images.Media.IS_PENDING, 0) }
        complete = resolver.update(uri, ready, null, null) == 1
        return complete
    } catch (_: Exception) {
        return false
    } finally {
        if (!complete) {
            try {
                resolver.delete(uri, null, null)
            } catch (_: Exception) {
                // Best effort: a failed write must not be published.
            }
        }
    }
}
