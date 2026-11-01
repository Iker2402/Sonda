package com.iker.sonda

import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Decodes the audio track of any file Android can play into 16-bit
 * little-endian PCM (mono, or interleaved stereo for the fusion), as fast as
 * the hardware allows (no real-time playback). Returns the sample rate of
 * the written data.
 */
object PcmDecoder {
    /**
     * [startUs]/[durationUs] limit the decoding to one part of the file
     * (durationUs <= 0: to the end). [fullRate] keeps the file's own sample
     * rate (the quality check needs the top octave); otherwise rates of
     * 32 kHz and more are halved, plenty for the visualiser. [stereo]
     * writes left and right (always at the file's own rate).
     */
    fun decode(
        input: String,
        output: String,
        startUs: Long = 0,
        durationUs: Long = 0,
        fullRate: Boolean = false,
        stereo: Boolean = false,
    ): Int {
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        try {
            extractor.setDataSource(input)
            var trackIndex = -1
            var format: MediaFormat? = null
            for (i in 0 until extractor.trackCount) {
                val f = extractor.getTrackFormat(i)
                val mime = f.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("audio/")) {
                    trackIndex = i
                    format = f
                    break
                }
            }
            if (trackIndex < 0 || format == null) {
                throw IllegalArgumentException("no audio track")
            }
            extractor.selectTrack(trackIndex)
            if (startUs > 0) extractor.seekTo(startUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            val endUs = if (durationUs > 0) startUs + durationUs else -1L
            val mime = format.getString(MediaFormat.KEY_MIME)!!
            val c = MediaCodec.createDecoderByType(mime)
            codec = c
            c.configure(format, null, null, 0)
            c.start()
            return decodeWith(extractor, c, format, output, endUs, fullRate || stereo, stereo)
        } finally {
            // Always give the decoder back: decoders are shared by the whole
            // phone, and one left open can stop the music player from
            // getting its own.
            codec?.let {
                try {
                    it.stop()
                } catch (e: Exception) {
                }
                try {
                    it.release()
                } catch (e: Exception) {
                }
            }
            try {
                extractor.release()
            } catch (e: Exception) {
            }
        }
    }

    private fun decodeWith(
        extractor: MediaExtractor,
        codec: MediaCodec,
        format: MediaFormat,
        output: String,
        endUs: Long,
        fullRate: Boolean,
        stereo: Boolean,
    ): Int {

        var sampleRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
        var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
        var pcmFloat = false
        // Halve rates >= 32 kHz: plenty for a visualiser and half the file.
        var decimate = !fullRate && sampleRate >= 32000
        val out = BufferedOutputStream(FileOutputStream(File(output)), 1 shl 16)
        val info = MediaCodec.BufferInfo()
        var inputDone = false
        var outputDone = false
        var carry = 0
        var haveCarry = false
        val tmp = ByteArray(1 shl 16)
        var tmpLen = 0

        fun emit(sample: Int) {
            var s = sample
            if (decimate) {
                if (!haveCarry) {
                    carry = s; haveCarry = true; return
                }
                s = (carry + s) / 2
                haveCarry = false
            }
            if (tmpLen + 2 > tmp.size) {
                out.write(tmp, 0, tmpLen); tmpLen = 0
            }
            tmp[tmpLen++] = (s and 0xff).toByte()
            tmp[tmpLen++] = ((s shr 8) and 0xff).toByte()
        }

        // Stereo: left and right as they are (a mono file on both sides;
        // more channels: the front pair).
        fun emitPair(l: Int, r: Int) {
            if (tmpLen + 4 > tmp.size) {
                out.write(tmp, 0, tmpLen); tmpLen = 0
            }
            tmp[tmpLen++] = (l and 0xff).toByte()
            tmp[tmpLen++] = ((l shr 8) and 0xff).toByte()
            tmp[tmpLen++] = (r and 0xff).toByte()
            tmp[tmpLen++] = ((r shr 8) and 0xff).toByte()
        }

        try {
            while (!outputDone) {
                if (!inputDone) {
                    val inIndex = codec.dequeueInputBuffer(10_000)
                    if (inIndex >= 0) {
                        val buf = codec.getInputBuffer(inIndex)!!
                        val n = extractor.readSampleData(buf, 0)
                        if (n < 0 || (endUs > 0 && extractor.sampleTime > endUs)) {
                            codec.queueInputBuffer(inIndex, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            codec.queueInputBuffer(inIndex, 0, n, extractor.sampleTime, 0)
                            extractor.advance()
                        }
                    }
                }
                val outIndex = codec.dequeueOutputBuffer(info, 10_000)
                when {
                    outIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val f = codec.outputFormat
                        sampleRate = f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        channels = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        decimate = !fullRate && sampleRate >= 32000
                        pcmFloat = f.containsKey(MediaFormat.KEY_PCM_ENCODING) &&
                            f.getInteger(MediaFormat.KEY_PCM_ENCODING) == AudioFormat.ENCODING_PCM_FLOAT
                    }
                    outIndex >= 0 -> {
                        val buf = codec.getOutputBuffer(outIndex)!!
                        buf.position(info.offset)
                        buf.limit(info.offset + info.size)
                        val bb: ByteBuffer = buf.slice().order(ByteOrder.LITTLE_ENDIAN)
                        if (stereo) {
                            val right = if (channels > 1) 1 else 0
                            if (pcmFloat) {
                                val fb = bb.asFloatBuffer()
                                val frames = fb.remaining() / channels
                                for (i in 0 until frames) {
                                    val l = (fb.get(i * channels) * 32767f).toInt().coerceIn(-32768, 32767)
                                    val r = (fb.get(i * channels + right) * 32767f).toInt().coerceIn(-32768, 32767)
                                    emitPair(l, r)
                                }
                            } else {
                                val sb = bb.asShortBuffer()
                                val frames = sb.remaining() / channels
                                for (i in 0 until frames) {
                                    emitPair(sb.get(i * channels).toInt(), sb.get(i * channels + right).toInt())
                                }
                            }
                        } else if (pcmFloat) {
                            val fb = bb.asFloatBuffer()
                            val frames = fb.remaining() / channels
                            for (i in 0 until frames) {
                                var acc = 0f
                                for (c in 0 until channels) acc += fb.get(i * channels + c)
                                emit(((acc / channels) * 32767f).toInt().coerceIn(-32768, 32767))
                            }
                        } else {
                            val sb = bb.asShortBuffer()
                            val frames = sb.remaining() / channels
                            for (i in 0 until frames) {
                                var acc = 0
                                for (c in 0 until channels) acc += sb.get(i * channels + c)
                                emit(acc / channels)
                            }
                        }
                        codec.releaseOutputBuffer(outIndex, false)
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) outputDone = true
                    }
                }
            }
            out.write(tmp, 0, tmpLen)
        } finally {
            out.close()
        }
        return if (decimate) sampleRate / 2 else sampleRate
    }
}
