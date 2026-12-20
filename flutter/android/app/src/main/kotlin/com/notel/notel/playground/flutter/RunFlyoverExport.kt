package com.notel.notel.playground.flutter

import android.app.Activity
import android.content.ClipData
import android.content.Context
import android.content.ContentValues
import android.content.Intent
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.media.MediaMuxer
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.Closeable
import java.io.File
import java.nio.ByteBuffer
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

internal const val FLYOVER_WIDTH = 720
internal const val FLYOVER_HEIGHT = 1280
internal const val FLYOVER_FPS = 15
internal const val FLYOVER_FRAMES = FLYOVER_FPS * 15
private const val FRAME_BYTES = FLYOVER_WIDTH * FLYOVER_HEIGHT * 4
private const val MIME = MediaFormat.MIMETYPE_VIDEO_AVC
private const val SHARE_LIFETIME_MS = 15 * 60 * 1000L
private const val WAIT_US = 10_000L

internal class FlyoverCodec(file: File) : Closeable {
    companion object {
        private fun format() = MediaFormat.createVideoFormat(MIME, FLYOVER_WIDTH, FLYOVER_HEIGHT).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible)
            setInteger(MediaFormat.KEY_BIT_RATE, 2_400_000)
            setInteger(MediaFormat.KEY_FRAME_RATE, FLYOVER_FPS)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        }

        private fun encoderName(): String? =
            MediaCodecList(MediaCodecList.REGULAR_CODECS).findEncoderForFormat(format())

        fun supported(): Boolean = try {
            encoderName() != null
        } catch (_: Exception) {
            false
        }
    }

    private val encoder = MediaCodec.createByCodecName(
        encoderName() ?: error("Unsupported H.264 configuration")
    )
    private var muxer: MediaMuxer? = null
    private var codecStarted = false
    private var track = -1
    private var index = 0
    private var finished = false
    private val info = MediaCodec.BufferInfo()

    init {
        try {
            encoder.configure(format(), null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            muxer = MediaMuxer(file.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            encoder.start()
            codecStarted = true
        } catch (e: Exception) {
            close()
            throw e
        }
    }

    fun addFrame(rgba: ByteArray, active: () -> Boolean) {
        check(rgba.size == FRAME_BYTES && index < FLYOVER_FRAMES && !finished)
        val input = inputBuffer(active)
        val image = encoder.getInputImage(input) ?: error("Encoder cannot accept flexible YUV")
        val size = FLYOVER_WIDTH * FLYOVER_HEIGHT
        val planes = image.planes
        check(planes.size == 3)
        writeFlyoverYuv(rgba, FLYOVER_WIDTH, FLYOVER_HEIGHT, planes.map {
            YuvPlane(it.buffer, it.rowStride, it.pixelStride)
        }, active)
        // Do not close the Image: queueInputBuffer transfers its ownership.
        encoder.queueInputBuffer(input, 0, size + size / 2, pts(index++), 0)
        drain(false, active)
    }

    fun finish(active: () -> Boolean) {
        check(index == FLYOVER_FRAMES && !finished)
        val input = inputBuffer(active)
        encoder.queueInputBuffer(input, 0, 0, pts(index), MediaCodec.BUFFER_FLAG_END_OF_STREAM)
        drain(true, active)
        check(track >= 0)
        finished = true
        muxer?.stop()
        track = -1
        close()
    }

    private fun inputBuffer(active: () -> Boolean): Int {
        repeat(500) {
            check(active())
            val input = encoder.dequeueInputBuffer(WAIT_US)
            if (input >= 0) return input
            drain(false, active)
        }
        error("Encoder input deadline")
    }

    private fun drain(end: Boolean, active: () -> Boolean) {
        var misses = 0
        while (true) {
            check(active())
            val output = encoder.dequeueOutputBuffer(info, if (end) WAIT_US else 0)
            when (output) {
                MediaCodec.INFO_TRY_AGAIN_LATER -> {
                    if (!end) return
                    check(++misses < 500)
                }
                MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    check(track < 0)
                    val current = muxer ?: error("No muxer")
                    track = current.addTrack(encoder.outputFormat)
                    current.start()
                }
                else -> if (output >= 0) {
                    val eos = (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0
                    try {
                        if (info.size > 0 &&
                            (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0
                        ) {
                            val bytes = encoder.getOutputBuffer(output) ?: error("No encoded frame")
                            check(track >= 0)
                            bytes.position(info.offset)
                            bytes.limit(info.offset + info.size)
                            muxer?.writeSampleData(track, bytes, info)
                        }
                    } finally {
                        encoder.releaseOutputBuffer(output, false)
                    }
                    if (eos) return
                }
            }
        }
    }

    override fun close() {
        if (codecStarted) runCatching { encoder.stop() }
        codecStarted = false
        runCatching { encoder.release() }
        if (track >= 0) runCatching { muxer?.stop() }
        track = -1
        runCatching { muxer?.release() }
        muxer = null
    }

    private fun pts(frame: Int) = frame * 1_000_000L / FLYOVER_FPS
}

internal class YuvPlane(private val buffer: ByteBuffer, private val row: Int, private val pixel: Int) {
    private val base = buffer.position()
    fun put(x: Int, y: Int, v: Int) {
        buffer.put(base + y * row + x * pixel, v.coerceIn(0, 255).toByte())
    }
}

internal fun writeFlyoverYuv(
    rgba: ByteArray,
    width: Int,
    height: Int,
    planes: List<YuvPlane>,
    active: () -> Boolean,
) {
    val (luma, cb, cr) = planes
    for (y in 0 until height step 2) {
        if (y % 32 == 0) check(active())
        for (x in 0 until width step 2) {
            var sumR = 0
            var sumG = 0
            var sumB = 0
            for (dy in 0..1) for (dx in 0..1) {
                val offset = ((y + dy) * width + x + dx) * 4
                val r = rgba[offset].toInt() and 255
                val g = rgba[offset + 1].toInt() and 255
                val b = rgba[offset + 2].toInt() and 255
                sumR += r
                sumG += g
                sumB += b
                luma.put(x + dx, y + dy, ((66 * r + 129 * g + 25 * b + 128) shr 8) + 16)
            }
            val r = (sumR + 2) shr 2
            val g = (sumG + 2) shr 2
            val b = (sumB + 2) shr 2
            cb.put(x / 2, y / 2, ((-38 * r - 74 * g + 112 * b + 128) shr 8) + 128)
            cr.put(x / 2, y / 2, ((112 * r - 94 * g - 18 * b + 128) shr 8) + 128)
        }
    }
}

/** Foreground only. Accepts rendered RGBA pixels, never GPS data or account IDs. */
internal class RunFlyoverExportBridge(private val activity: Activity, messenger: BinaryMessenger) {
    private data class Job(val id: String, val file: File, val cancelled: AtomicBoolean = AtomicBoolean()) {
        var codec: FlyoverCodec? = null // worker only
        var complete = false          // worker only
    }

    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val cache = File(activity.cacheDir, "tabs-flyover")
    private val shares = File(activity.cacheDir, "tabs-flyover-shares")
    private val channel = MethodChannel(messenger, "tabs/run_flyover")
    private var job: Job? = null // main only
    private var foreground = false
    private val disposed = AtomicBoolean()
    private val app = activity.applicationContext

    init {
        channel.setMethodCallHandler { call, result ->
            val id = call.argument<String>("id")
            when (call.method) {
                "capability" -> worker.execute {
                    val supported = FlyoverCodec.supported()
                    main.post { result.success(mapOf("encode" to supported,
                        "save" to (supported && Build.VERSION.SDK_INT >= 29))) }
                }
                "start" -> begin(id, result)
                "cancel" -> {
                    if (job?.id == id) cancel()
                    result.success(null)
                }
                "frame" -> withJob(id, result) { current ->
                    val bytes = call.argument<ByteArray>("bytes")
                    check(bytes != null && bytes.size == FRAME_BYTES)
                    val codec = current.codec ?: error("Export not active")
                    codec.addFrame(bytes) { active(current) }
                    true
                }
                "finish" -> withJob(id, result) { current ->
                    val codec = current.codec ?: error("Export not active")
                    codec.finish { active(current) }
                    current.codec = null
                    check(current.file.length() > 0)
                    current.complete = true
                    current.file.absolutePath
                }
                "save" -> withJob(id, result) { current ->
                    check(current.complete && Build.VERSION.SDK_INT >= 29)
                    runCatching { saveFlyoverToMovies(app, current.file) { active(current) } != null }
                        .getOrDefault(false)
                }
                "share" -> share(id, result)
                else -> result.notImplemented()
            }
        }
        worker.execute {
            cache.deleteRecursively()
            shares.listFiles()?.filter { System.currentTimeMillis() - it.lastModified() >= SHARE_LIFETIME_MS }
                ?.forEach { it.deleteRecursively() }
        }
    }

    private fun active(j: Job) = !j.cancelled.get() && !disposed.get()

    fun resume() { foreground = true }

    fun stop() {
        foreground = false
        cancel()
    }

    fun dispose() {
        stop()
        disposed.set(true)
        channel.setMethodCallHandler(null)
        worker.shutdown()
    }

    private fun cancel() {
        val current = job ?: return
        job = null
        current.cancelled.set(true)
        worker.execute { clean(current) }
    }

    private fun clean(current: Job) {
        runCatching { current.codec?.close() }
        current.codec = null
        current.file.delete()
    }

    private fun begin(id: String?, result: MethodChannel.Result) {
        if (!foreground || id == null || !id.matches(Regex("[0-9a-f]{32}")) || job != null) {
            result.error("NOT_READY", "Video export is unavailable.", null)
            return
        }
        val current = Job(id, File(cache, "$id.mp4"))
        job = current
        work(current, result) {
            check(cache.exists() || cache.mkdirs())
            current.codec = FlyoverCodec(current.file)
            true
        }
    }

    private fun withJob(id: String?, result: MethodChannel.Result, op: (Job) -> Any) {
        val current = job
        if (!foreground || current == null || current.id != id) {
            result.error("NOT_READY", "Video export is unavailable.", null)
            return
        }
        work(current, result) { op(current) }
    }

    private fun work(current: Job, result: MethodChannel.Result, action: () -> Any) {
        worker.execute {
            try {
                check(active(current))
                val value = action()
                main.post {
                    if (active(current) && job === current) result.success(value)
                    else result.error("CANCELLED", "Video export was cancelled.", null)
                }
            } catch (_: Exception) {
                clean(current)
                main.post {
                    if (job === current) job = null
                    result.error(if (active(current)) "EXPORT_FAILED" else "CANCELLED",
                        "Could not complete the video.", null)
                }
            }
        }
    }

    private fun share(id: String?, result: MethodChannel.Result) {
        val current = job
        if (!foreground || current == null || current.id != id) {
            result.error("NOT_READY", "Video export is unavailable.", null)
            return
        }
        worker.execute {
            val folder = File(shares, UUID.randomUUID().toString())
            try {
                check(active(current) && current.complete && folder.mkdirs())
                val copy = current.file.copyTo(File(folder, "Tabs-route-animation.mp4"))
                val intent = createFlyoverShareIntent(app, copy)
                main.post {
                    try {
                        check(active(current) && foreground && job === current)
                        activity.startActivity(Intent.createChooser(intent, "Share route animation"))
                        main.postDelayed({ folder.deleteRecursively() }, SHARE_LIFETIME_MS)
                        result.success(true)
                    } catch (_: Exception) {
                        folder.deleteRecursively()
                        result.success(false)
                    }
                }
            } catch (_: Exception) {
                folder.deleteRecursively()
                main.post { result.success(false) }
            }
        }
    }
}

/** A MediaStore row is invisible until an explicit save has fully completed. */
@android.annotation.TargetApi(29)
internal fun saveFlyoverToMovies(context: Context, file: File, active: () -> Boolean): Uri? {
    if (!active()) return null
    val values = ContentValues().apply {
        put(MediaStore.Video.Media.DISPLAY_NAME, "Tabs-route-animation-${UUID.randomUUID()}.mp4")
        put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
        put(MediaStore.Video.Media.RELATIVE_PATH, "${Environment.DIRECTORY_MOVIES}/Tabs")
        put(MediaStore.Video.Media.IS_PENDING, 1)
    }
    val resolver = context.contentResolver
    val media = MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
    val uri = resolver.insert(media, values) ?: return null
    var complete = false
    try {
        resolver.openOutputStream(uri, "w")?.use { out ->
            file.inputStream().use { input ->
                val buffer = ByteArray(64 * 1024)
                while (active()) {
                    val n = input.read(buffer)
                    if (n < 0) break
                    out.write(buffer, 0, n)
                }
            }
        } ?: return null
        if (!active()) return null
        complete = resolver.update(uri, ContentValues().apply {
            put(MediaStore.Video.Media.IS_PENDING, 0)
        }, null, null) == 1
        return if (complete) uri else null
    } finally {
        if (!complete) runCatching { resolver.delete(uri, null, null) }
    }
}

/** The chooser gets a single temporary video URI, never route hierarchy data. */
internal fun createFlyoverShareIntent(context: Context, file: File): Intent {
    val uri = FileProvider.getUriForFile(context, "${context.packageName}.provider", file)
    return Intent(Intent.ACTION_SEND).apply {
        type = "video/mp4"
        putExtra(Intent.EXTRA_STREAM, uri)
        clipData = ClipData.newRawUri("Tabs route animation", uri)
        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }
}
