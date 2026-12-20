package com.notel.notel.playground.flutter

import android.content.Intent
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import android.provider.MediaStore
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class RunFlyoverCodecInstrumentedTest {
    @Test
    fun encodesFullPortraitClipAndDecodesMovingPixels() {
        assertTrue("Emulator should support a flexible YUV H.264 encoder", FlyoverCodec.supported())
        val cache = InstrumentationRegistry.getInstrumentation().targetContext.cacheDir
        val file = File(cache, "synthetic-flyover-test.mp4")
        try {
            val frame = ByteArray(FLYOVER_WIDTH * FLYOVER_HEIGHT * 4) { 0xFF.toByte() }
            FlyoverCodec(file).use { codec ->
                for (n in 0 until FLYOVER_FRAMES) {
                    val from = n * 2
                    for (y in 0 until FLYOVER_HEIGHT) for (x in 0 until FLYOVER_WIDTH) {
                        val offset = (y * FLYOVER_WIDTH + x) * 4
                        frame[offset] = if (x in from until from + 30) 100.toByte() else 240.toByte()
                        frame[offset + 1] = if (x in from until from + 30) 42.toByte() else 240.toByte()
                        frame[offset + 2] = if (x in from until from + 30) 210.toByte() else 240.toByte()
                    }
                    codec.addFrame(frame) { true }
                }
                codec.finish { true }
            }
            assertTrue(file.length() > 16 * 1024)
            val reader = MediaExtractor()
            try {
                reader.setDataSource(file.absolutePath)
                assertEquals(1, reader.trackCount)
                val format = reader.getTrackFormat(0)
                assertEquals("video/avc", format.getString(MediaFormat.KEY_MIME))
                assertEquals(720, format.getInteger(MediaFormat.KEY_WIDTH))
                assertEquals(1280, format.getInteger(MediaFormat.KEY_HEIGHT))
                reader.selectTrack(0)
                var samples = 0
                while (reader.sampleTime >= 0) {
                    samples++
                    reader.advance()
                }
                assertEquals(225, samples)
            } finally { reader.release() }

            val decoder = MediaMetadataRetriever()
            try {
                decoder.setDataSource(file.absolutePath)
                val duration = decoder.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)!!.toInt()
                assertTrue("duration=$duration", duration in 14900..15100)
                val initial = decoder.getFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST)!!
                val later = decoder.getFrameAtTime(9_000_000, MediaMetadataRetriever.OPTION_CLOSEST)!!
                assertNotEquals(initial.getPixel(10, 320), later.getPixel(10, 320))
                initial.recycle()
                later.recycle()
            } finally { decoder.release() }

            val context = InstrumentationRegistry.getInstrumentation().targetContext
            val resolver = context.contentResolver
            val gallery = saveFlyoverToMovies(context, file) { true }!!
            try {
                assertEquals("video/mp4", resolver.getType(gallery))
                resolver.query(gallery, arrayOf(MediaStore.Video.Media.IS_PENDING), null, null, null)?.use {
                    assertTrue(it.moveToFirst())
                    assertEquals(0, it.getInt(0))
                }
                assertArrayEquals(file.readBytes(), resolver.openInputStream(gallery)!!.use { it.readBytes() })
            } finally {
                resolver.delete(gallery, null, null)
            }
            val share = createFlyoverShareIntent(context, file)
            assertEquals(Intent.ACTION_SEND, share.action)
            assertEquals("video/mp4", share.type)
            assertTrue(share.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION != 0)
            val uri = share.clipData!!.getItemAt(0).uri
            assertEquals("content", uri.scheme)
            assertArrayEquals(file.readBytes(), resolver.openInputStream(uri)!!.use { it.readBytes() })
            assertNull(saveFlyoverToMovies(context, file) { false });
        } finally {
            assertTrue(!file.exists() || file.delete())
        }
    }

    @Test
    fun interruptedJobCannotAcceptPixels() {
        val cache = InstrumentationRegistry.getInstrumentation().targetContext.cacheDir
        val file = File(cache, "synthetic-flyover-cancel-test.mp4")
        try {
            FlyoverCodec(file).use { codec ->
                val bytes = ByteArray(FLYOVER_WIDTH * FLYOVER_HEIGHT * 4)
                assertThrows(IllegalStateException::class.java) {
                    codec.addFrame(bytes) { false }
                }
            }
        } finally {
            assertTrue(!file.exists() || file.delete())
        }
    }
}
