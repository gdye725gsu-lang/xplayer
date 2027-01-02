package com.tntlikely.xplayer

import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.os.Build
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.roundToInt

/**
 * Decodes a short live/VOD audio window (default ~4.8s) into 16 kHz mono 16-bit
 * little-endian PCM for native ggml-org/whisper.cpp inference on Android.
 */
object AudioPcmExtractor {
    private const val TARGET_SAMPLE_RATE = 16000

    fun extractPcm16kMono(
        url: String,
        headers: Map<String, String>?,
        durationMs: Int,
        startOffsetMs: Long = 0L
    ): ByteArray {
        if (url.isBlank()) return ByteArray(0)
        val maxDurationUs = durationMs.coerceIn(1000, 12000) * 1000L
        val deadlineMs = System.currentTimeMillis() + 7500L

        var extractor: MediaExtractor? = null
        var codec: MediaCodec? = null
        val monoSamples = ArrayList<Short>(TARGET_SAMPLE_RATE * 6)
        var sourceRate = TARGET_SAMPLE_RATE
        var sourceChannels = 1
        var pcmEncoding = AudioFormat.ENCODING_PCM_16BIT

        try {
            extractor = MediaExtractor()
            val effectiveHeaders = HashMap<String, String>()
            if (!headers.isNullOrEmpty()) {
                effectiveHeaders.putAll(headers)
            }
            if (url.startsWith("http://", ignoreCase = true) ||
                url.startsWith("https://", ignoreCase = true)
            ) {
                val hasUa = effectiveHeaders.keys.any { it.equals("User-Agent", ignoreCase = true) }
                if (!hasUa) {
                    effectiveHeaders["User-Agent"] = "XPlayer/2.8.5"
                }
                extractor.setDataSource(url, effectiveHeaders)
            } else if (effectiveHeaders.isNotEmpty()) {
                extractor.setDataSource(url, effectiveHeaders)
            } else {
                extractor.setDataSource(url)
            }

            var audioTrackIndex = -1
            var trackFormat: MediaFormat? = null
            for (i in 0 until extractor.trackCount) {
                val fmt = extractor.getTrackFormat(i)
                val mime = fmt.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("audio/")) {
                    audioTrackIndex = i
                    trackFormat = fmt
                    break
                }
            }
            if (audioTrackIndex < 0 || trackFormat == null) {
                return ByteArray(0)
            }

            extractor.selectTrack(audioTrackIndex)
            if (startOffsetMs > 0L) {
                try {
                    extractor.seekTo(startOffsetMs * 1000L, MediaExtractor.SEEK_TO_CLOSEST_SYNC)
                } catch (_: Exception) {}
            }
            val mime = trackFormat.getString(MediaFormat.KEY_MIME) ?: return ByteArray(0)
            if (trackFormat.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                sourceRate = trackFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            }
            if (trackFormat.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                sourceChannels = trackFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT).coerceAtLeast(1)
            }

            codec = MediaCodec.createDecoderByType(mime)
            codec.configure(trackFormat, null, null, 0)
            codec.start()

            val bufferInfo = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false
            var firstPtsUs = -1L

            while (!outputDone && System.currentTimeMillis() < deadlineMs) {
                if (!inputDone) {
                    val inIdx = codec.dequeueInputBuffer(10_000)
                    if (inIdx >= 0) {
                        val inBuf: ByteBuffer? = codec.getInputBuffer(inIdx)
                        if (inBuf != null) {
                            val sampleSize = extractor.readSampleData(inBuf, 0)
                            val ptsUs = extractor.sampleTime
                            if (firstPtsUs < 0 && ptsUs >= 0) {
                                firstPtsUs = ptsUs
                            }
                            val reachedWindow =
                                firstPtsUs >= 0 && ptsUs >= 0 && (ptsUs - firstPtsUs) >= maxDurationUs
                            if (sampleSize < 0 || reachedWindow) {
                                codec.queueInputBuffer(
                                    inIdx,
                                    0,
                                    0,
                                    0L,
                                    MediaCodec.BUFFER_FLAG_END_OF_STREAM
                                )
                                inputDone = true
                            } else {
                                codec.queueInputBuffer(inIdx, 0, sampleSize, ptsUs.coerceAtLeast(0L), 0)
                                extractor.advance()
                            }
                        }
                    }
                }

                val outIdx = codec.dequeueOutputBuffer(bufferInfo, 10_000)
                when {
                    outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val outFmt = codec.outputFormat
                        if (outFmt.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                            sourceRate = outFmt.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        }
                        if (outFmt.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                            sourceChannels =
                                outFmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT).coerceAtLeast(1)
                        }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N &&
                            outFmt.containsKey(MediaFormat.KEY_PCM_ENCODING)
                        ) {
                            pcmEncoding = outFmt.getInteger(MediaFormat.KEY_PCM_ENCODING)
                        }
                    }
                    outIdx >= 0 -> {
                        val outBuf = codec.getOutputBuffer(outIdx)
                        if (outBuf != null && bufferInfo.size > 0) {
                            outBuf.position(bufferInfo.offset)
                            outBuf.limit(bufferInfo.offset + bufferInfo.size)
                            outBuf.order(ByteOrder.LITTLE_ENDIAN)
                            appendDownmixedMono(outBuf, sourceChannels, pcmEncoding, monoSamples)
                        }
                        codec.releaseOutputBuffer(outIdx, false)
                        if ((bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                            outputDone = true
                        }
                        val decodedDurationMs =
                            if (sourceRate > 0) (monoSamples.size * 1000L) / sourceRate else 0L
                        if (decodedDurationMs >= durationMs) {
                            outputDone = true
                        }
                    }
                }
            }
        } catch (_: Exception) {
            // Return whatever audio was decoded so far (or empty on connection error).
        } finally {
            try {
                codec?.stop()
            } catch (_: Exception) {}
            try {
                codec?.release()
            } catch (_: Exception) {}
            try {
                extractor?.release()
            } catch (_: Exception) {}
        }

        if (monoSamples.isEmpty() || sourceRate <= 0) {
            return ByteArray(0)
        }
        return resampleTo16kLeBytes(monoSamples, sourceRate)
    }

    private fun appendDownmixedMono(
        buf: ByteBuffer,
        channels: Int,
        pcmEncoding: Int,
        outMono: ArrayList<Short>
    ) {
        if (pcmEncoding == AudioFormat.ENCODING_PCM_FLOAT) {
            val floatBuf = buf.asFloatBuffer()
            val frames = floatBuf.remaining() / channels
            for (f in 0 until frames) {
                var sum = 0f
                for (c in 0 until channels) {
                    sum += floatBuf.get()
                }
                val mono = ((sum / channels).coerceIn(-1f, 1f) * 32767f).roundToInt()
                outMono.add(mono.coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort())
            }
        } else {
            val shortBuf = buf.asShortBuffer()
            val frames = shortBuf.remaining() / channels
            for (f in 0 until frames) {
                var sum = 0
                for (c in 0 until channels) {
                    sum += shortBuf.get().toInt()
                }
                val mono = sum / channels
                outMono.add(mono.coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort())
            }
        }
    }

    private fun resampleTo16kLeBytes(samples: List<Short>, srcRate: Int): ByteArray {
        val outCount = if (srcRate == TARGET_SAMPLE_RATE) {
            samples.size
        } else {
            ((samples.size.toLong() * TARGET_SAMPLE_RATE) / srcRate).toInt().coerceAtLeast(1)
        }
        val out = ByteArrayOutputStream(outCount * 2)
        if (srcRate == TARGET_SAMPLE_RATE) {
            for (s in samples) {
                val v = s.toInt()
                out.write(v and 0xFF)
                out.write((v shr 8) and 0xFF)
            }
            return out.toByteArray()
        }
        val ratio = srcRate.toDouble() / TARGET_SAMPLE_RATE.toDouble()
        val lastIdx = samples.size - 1
        for (i in 0 until outCount) {
            val pos = i * ratio
            val idx0 = pos.toInt().coerceIn(0, lastIdx)
            val idx1 = (idx0 + 1).coerceAtMost(lastIdx)
            val frac = pos - idx0
            val s0 = samples[idx0].toDouble()
            val s1 = samples[idx1].toDouble()
            val interp = (s0 + (s1 - s0) * frac).roundToInt()
                .coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt())
            out.write(interp and 0xFF)
            out.write((interp shr 8) and 0xFF)
        }
        return out.toByteArray()
    }
}
