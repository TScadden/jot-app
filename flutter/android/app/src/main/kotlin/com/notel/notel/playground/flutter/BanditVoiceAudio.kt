package com.notel.notel.playground.flutter

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.atomic.AtomicInteger

/** Foreground-only, bounded mono PCM bridge. No recordings persisted. */
internal class BanditVoiceAudio(private val context: Context) {
    companion object {
        const val METHOD = "com.notel.notel.playground.flutter/bandit_voice_audio"
        const val EVENTS = "com.notel.notel.playground.flutter/bandit_voice_pcm"
        private const val RATE = 24000
        private const val FRAME_BYTES = 1920 // 40 ms
    }
    private val handler = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null
    @Volatile private var running = false
    @Volatile private var recording = false
    private val captureEpoch = AtomicInteger()
    private val playEpoch = AtomicInteger()
    private val pendingCapture = AtomicInteger()
    private var record: AudioRecord? = null
    private var canceler: AcousticEchoCanceler? = null
    private var track: AudioTrack? = null
    private var captureThread: Thread? = null
    private var playThread: Thread? = null
    private var oldMode: Int? = null
    private data class Chunk(val epoch: Int, val data: ByteArray)
    private val queue = ArrayBlockingQueue<Chunk>(24)

    fun install(messenger: BinaryMessenger) {
        EventChannel(messenger, EVENTS).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) { sink = events }
            override fun onCancel(arguments: Any?) { stop(); sink = null }
        })
        MethodChannel(messenger, METHOD).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "start" -> { start(); result.success(null) }
                    "mute" -> {
                        if (call.arguments == true) stopCapture() else if (running) startCapture()
                        result.success(null)
                    }
                    "play" -> {
                        val data = call.arguments as? ByteArray
                        if (!running || data == null || data.isEmpty() || data.size > 192000 ||
                            data.size % 2 != 0 || !queue.offer(Chunk(playEpoch.get(), data))) {
                            result.error("AUDIO_PLAYBACK", "Voice playback unavailable.", null)
                        } else result.success(null)
                    }
                    "flush" -> { flush(); result.success(null) }
                    "stop" -> { stop(); result.success(null) }
                    else -> result.notImplemented()
                }
            } catch (_: Exception) {
                stop()
                result.error("AUDIO_UNAVAILABLE", "Voice audio unavailable on this device.", null)
            }
        }
    }
    private fun start() {
        if (running) return
        if (sink == null || ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO)
                != PackageManager.PERMISSION_GRANTED) throw SecurityException("Mic permission required")
        val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        oldMode = audioManager.mode
        audioManager.mode = AudioManager.MODE_IN_COMMUNICATION
        val min = AudioTrack.getMinBufferSize(RATE, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
        if (min <= 0) throw IllegalStateException("Playback format unavailable")
        val t = AudioTrack.Builder()
            .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
            .setAudioFormat(AudioFormat.Builder().setSampleRate(RATE).setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT).build())
            .setBufferSizeInBytes(maxOf(min, FRAME_BYTES * 4))
            .setTransferMode(AudioTrack.MODE_STREAM).build()
        track = t
        if (t.state != AudioTrack.STATE_INITIALIZED) throw IllegalStateException("Playback unavailable")
        t.play()
        running = true
        playThread = Thread({
            try {
                while (running && track === t) {
                    val chunk = queue.take()
                    var offset = 0
                    while (running && track === t && chunk.epoch == playEpoch.get() && offset < chunk.data.size) {
                        val n = t.write(chunk.data, offset, chunk.data.size - offset, AudioTrack.WRITE_NON_BLOCKING)
                        if (n < 0) throw IllegalStateException("Playback failed")
                        if (n == 0) Thread.sleep(8) else offset += n
                    }
                }
            } catch (_: InterruptedException) { }
            catch (_: Exception) { handler.post { if (running && track === t) fail() } }
        }, "bandit-playback").apply { start() }
        startCapture()
    }
    private fun startCapture() {
        if (recording) return
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO)
            != PackageManager.PERMISSION_GRANTED) throw SecurityException("Mic permission required")
        val min = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        if (min <= 0) throw IllegalStateException("Capture format unavailable")
        val r = AudioRecord(MediaRecorder.AudioSource.VOICE_COMMUNICATION, RATE,
            AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, maxOf(min, FRAME_BYTES * 4))
        record = r
        if (r.state != AudioRecord.STATE_INITIALIZED) throw IllegalStateException("Capture unavailable")
        if (AcousticEchoCanceler.isAvailable()) {
            canceler = AcousticEchoCanceler.create(r.audioSessionId)
            canceler?.enabled = true
        }
        r.startRecording()
        if (r.recordingState != AudioRecord.RECORDSTATE_RECORDING) throw IllegalStateException("Capture unavailable")
        recording = true
        val epoch = captureEpoch.incrementAndGet()
        captureThread = Thread({
            val buffer = ByteArray(FRAME_BYTES)
            try {
                while (running && recording && epoch == captureEpoch.get()) {
                    val n = r.read(buffer, 0, buffer.size)
                    if (n < 0) throw IllegalStateException("Capture failed")
                    if (n <= 0) continue
                    if (pendingCapture.get() >= 4) continue
                    val copy = buffer.copyOf(n)
                    pendingCapture.incrementAndGet()
                    handler.post {
                        pendingCapture.decrementAndGet()
                        if (running && recording && epoch == captureEpoch.get()) sink?.success(copy)
                    }
                }
            } catch (_: Exception) { handler.post { if (running && recording && epoch == captureEpoch.get()) fail() } }
        }, "bandit-capture").apply { start() }
    }
    private fun stopCapture() {
        recording = false
        captureEpoch.incrementAndGet()
        val r = record
        record = null
        try { r?.stop() } catch (_: Exception) {}
        captureThread?.interrupt()
        captureThread = null
        try { canceler?.release() } catch (_: Exception) {}
        canceler = null
        try { r?.release() } catch (_: Exception) {}
    }
    private fun flush() {
        playEpoch.incrementAndGet()
        queue.clear()
        val t = track ?: return
        try { t.pause(); t.flush(); if (running) t.play() } catch (_: Exception) {}
    }
    private fun fail() { stop(); sink?.error("AUDIO_UNAVAILABLE", "Voice audio stopped.", null) }
    fun stop() {
        running = false
        stopCapture()
        flush()
        playThread?.interrupt()
        playThread = null
        val t = track
        track = null
        try { t?.stop() } catch (_: Exception) {}
        try { t?.release() } catch (_: Exception) {}
        oldMode?.let { mode ->
            try { (context.getSystemService(Context.AUDIO_SERVICE) as AudioManager).mode = mode } catch (_: Exception) {}
        }
        oldMode = null
    }
    fun stopForBackground() {
        val wasRunning = running
        stop()
        if (wasRunning) sink?.error("VOICE_BACKGROUND", "Voice call ended.", null)
    }
}