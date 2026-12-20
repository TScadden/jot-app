package com.notel.notel.playground.flutter

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Base64

class RunShareImageWriterTest {
    private fun png(): ByteArray = Base64.getDecoder().decode(
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNgYAAAAAMAASsJTYQAAAAASUVORK5CYII="
    )

    @Test
    fun acceptsTransparentPng() {
        assertTrue(isRunSharePng(png()))
    }

    @Test
    fun rejectsTruncationAndUnexpectedTrailingData() {
        val bytes = png()
        assertFalse(isRunSharePng(bytes.copyOf(bytes.size - 1)))
        assertFalse(isRunSharePng(bytes + byteArrayOf(0)))
    }

    @Test
    fun rejectsMalformedOrOversizedDimensionsAndPayloads() {
        assertFalse(isRunSharePng(png().also { it[16] = 1 }))
        assertFalse(isRunSharePng(png().also { it[0] = 0 }))
        assertFalse(isRunSharePng(ByteArray(8 * 1024 * 1024 + 1)))
    }
}
