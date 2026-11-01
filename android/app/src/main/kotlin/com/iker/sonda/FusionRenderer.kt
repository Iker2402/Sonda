package com.iker.sonda

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import androidx.annotation.OptIn
import androidx.media3.common.Effect
import androidx.media3.common.Format
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.util.Size
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.GaussianBlurWithFrameOverlaid
import androidx.media3.effect.OverlaySettings
import androidx.media3.effect.Presentation
import androidx.media3.effect.SpeedChangeEffect
import androidx.media3.effect.VideoCompositorSettings
import androidx.media3.transformer.Codec
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Writes a fusion file with Media3 Transformer (the phone's hardware
 * encoders): the mixed sound (a WAV made in Dart) as AAC, and the two songs'
 * pictures mixed in H.264, the base's picture over the second's with an
 * opacity that follows [Job.weights].
 *
 * Layout of the composition:
 *  - sequence 0: the base song's video (or cover) for the whole length;
 *  - sequence 1: black until the second song comes in, its video (at its
 *    speed, from the right point) or cover, black after it;
 *  - sequence 2: the sound.
 *
 * Which picture the compositor draws on top is decided by whichever input
 * gets going first, so the second song's frames are made two pixels taller:
 * the first size the compositor reports tells which one is on top, and the
 * opacities are set to match.
 *
 * If the phone cannot do the mix, it tries again with only the base's
 * picture, and then with only the sound. Must be used on the main thread.
 */
@OptIn(UnstableApi::class)
class FusionRenderer(private val context: Context) {
    class Job(
        val wav: String,
        val output: String,
        val videoA: String?,
        val imageA: String?,
        val videoB: String?,
        val imageB: String?,
        val durationUs: Long,
        val offsetUs: Long,
        val bStartUs: Long,
        val bEndUs: Long,
        val speedB: Float,
        val weights: FloatArray,
        val stepUs: Long,
        val width: Int,
        val height: Int,
    ) {
        val hasA get() = videoA != null || imageA != null
        val hasB get() = videoB != null || imageB != null
    }

    private var transformer: Transformer? = null
    private val holder = ProgressHolder()

    /** Who is waiting for the render in progress, and which one it is. */
    private var pending: ((String?, String?) -> Unit)? = null
    private var generation = 0

    /** 0..100, or -1 when not known. */
    fun progress(): Int {
        val t = transformer ?: return -1
        return if (t.getProgress(holder) == Transformer.PROGRESS_STATE_AVAILABLE) {
            holder.progress
        } else {
            -1
        }
    }

    /** Stops the render in progress; its caller gets an error. */
    fun cancel() {
        generation++
        transformer?.cancel()
        transformer = null
        val waiting = pending
        pending = null
        waiting?.invoke(null, "cancelado")
    }

    /**
     * Starts writing; [done] gets "full" (both pictures), "base" (only the
     * base's picture), "audio" (no picture) or an error message.
     */
    fun render(job: Job, done: (ok: String?, error: String?) -> Unit) {
        cancel()
        val levels = mutableListOf<String>()
        if (job.hasA && job.hasB) levels.add("full")
        if (job.hasA || job.hasB) levels.add("base")
        levels.add("audio")
        val gen = ++generation
        pending = done
        attempt(job, levels, 0, null) { level, error ->
            if (gen == generation && pending != null) {
                pending = null
                done(level, error)
            }
        }
    }

    private fun attempt(
        job: Job,
        levels: List<String>,
        index: Int,
        lastError: String?,
        done: (ok: String?, error: String?) -> Unit,
    ) {
        if (index >= levels.size) {
            done(null, lastError ?: "no se pudo escribir el archivo")
            return
        }
        val level = levels[index]
        File(job.output).delete()
        val composition = try {
            when (level) {
                "full" -> fullComposition(job)
                "base" -> singlePictureComposition(job)
                else -> audioComposition(job)
            }
        } catch (e: Exception) {
            attempt(job, levels, index + 1, e.message ?: e.toString(), done)
            return
        }
        val gen = generation
        val t = Transformer.Builder(context)
            .setAudioMimeType(MimeTypes.AUDIO_AAC)
            .setVideoMimeType(MimeTypes.VIDEO_H264)
            .setEncoderFactory(AacBitrate(DefaultEncoderFactory.Builder(context).build()))
            .addListener(object : Transformer.Listener {
                override fun onCompleted(composition: Composition, exportResult: ExportResult) {
                    if (gen != generation) return
                    transformer = null
                    done(level, null)
                }

                override fun onError(
                    composition: Composition,
                    exportResult: ExportResult,
                    exportException: ExportException,
                ) {
                    if (gen != generation) return
                    transformer = null
                    val why = "${exportException.errorCodeName}: ${exportException.message}"
                    attempt(job, levels, index + 1, why, done)
                }
            })
            .build()
        transformer = t
        try {
            t.start(composition, job.output)
        } catch (e: Exception) {
            transformer = null
            attempt(job, levels, index + 1, e.message ?: e.toString(), done)
        }
    }

    // ------------------------------------------------------------ pieces

    private fun sound(job: Job): EditedMediaItemSequence {
        val item = EditedMediaItem.Builder(MediaItem.fromUri(Uri.fromFile(File(job.wav))))
            .setRemoveVideo(true)
            .build()
        return EditedMediaItemSequence(listOf(item))
    }

    private fun audioComposition(job: Job): Composition =
        Composition.Builder(listOf(sound(job))).build()

    /** One picture: the base's, or the second's when the base has none. */
    private fun singlePictureComposition(job: Job): Composition {
        val pictures = if (job.hasA) {
            EditedMediaItemSequence(listOf(base(job, job.height)))
        } else {
            second(job, job.height)
        }
        return Composition.Builder(listOf(pictures, sound(job))).build()
    }

    private fun fullComposition(job: Job): Composition {
        val h = job.height
        val tallB = h + 2
        // 0: not known yet, 1: base on top, 2: second on top.
        val onTop = AtomicInteger(0)
        val settings = object : VideoCompositorSettings {
            override fun getOutputSize(inputSizes: List<Size>): Size {
                if (inputSizes.isNotEmpty()) {
                    onTop.compareAndSet(0, if (inputSizes[0].height == tallB) 2 else 1)
                }
                return Size(job.width, h)
            }

            override fun getOverlaySettings(inputId: Int, presentationTimeUs: Long): OverlaySettings {
                val w = weightAt(job, presentationTimeUs)
                val state = onTop.get()
                val alpha = if (inputId == 0) {
                    if (state == 1) 1f - w else 1f
                } else {
                    when (state) {
                        1 -> 1f
                        2 -> w
                        else -> 0f
                    }
                }
                return OverlaySettings.Builder().setAlphaScale(alpha.coerceIn(0f, 1f)).build()
            }
        }
        return Composition.Builder(
            listOf(
                EditedMediaItemSequence(listOf(base(job, h))),
                second(job, tallB),
                sound(job),
            ),
        )
            .setVideoCompositorSettings(settings)
            .build()
    }

    /** The base song's picture for the whole length. */
    private fun base(job: Job, height: Int): EditedMediaItem {
        val video = job.videoA
        return if (video != null) {
            videoItem(video, 0, job.durationUs, 1f, job.width, height)
        } else {
            imageItem(job.imageA!!, job.durationUs, job.width, height)
        }
    }

    /** Black, the second song's picture where it sounds, black. */
    private fun second(job: Job, height: Int): EditedMediaItemSequence {
        val frame = 1_000_000L / 30
        val start = job.bStartUs.coerceIn(0, job.durationUs)
        val end = job.bEndUs.coerceIn(start, job.durationUs)
        val items = mutableListOf<EditedMediaItem>()
        if (start >= frame) items.add(black(start, job.width, height))
        val video = job.videoB
        if (end - start >= frame) {
            if (video != null) {
                // The part of its own video that plays in [start, end).
                val from = ((start - job.offsetUs) * job.speedB).toLong().coerceAtLeast(0)
                val to = ((end - job.offsetUs) * job.speedB).toLong()
                items.add(videoItem(video, from, to, job.speedB, job.width, height))
            } else {
                items.add(imageItem(job.imageB!!, end - start, job.width, height))
            }
        }
        if (job.durationUs - end >= frame) {
            items.add(black(job.durationUs - end, job.width, height))
        }
        if (items.isEmpty()) items.add(black(job.durationUs, job.width, height))
        return EditedMediaItemSequence(items)
    }

    private fun videoItem(
        path: String,
        fromUs: Long,
        toUs: Long,
        speed: Float,
        width: Int,
        height: Int,
    ): EditedMediaItem {
        val clip = MediaItem.ClippingConfiguration.Builder()
            .setStartPositionMs(fromUs / 1000)
            .setEndPositionMs(max(fromUs + 1000, toUs) / 1000)
            .build()
        val media = MediaItem.Builder()
            .setUri(Uri.fromFile(File(path)))
            .setClippingConfiguration(clip)
            .build()
        val effects = mutableListOf<Effect>()
        if (abs(speed - 1f) > 0.001f) effects.add(SpeedChangeEffect(speed))
        effects.add(
            Presentation.createForWidthAndHeight(
                width,
                height,
                Presentation.LAYOUT_SCALE_TO_FIT_WITH_CROP,
            ),
        )
        return EditedMediaItem.Builder(media)
            .setRemoveAudio(true)
            .setEffects(Effects(listOf<AudioProcessor>(), effects))
            .build()
    }

    /**
     * A still for [durationUs]: the picture whole in the middle, over a
     * blurred copy of itself that fills the frame.
     */
    private fun imageItem(path: String, durationUs: Long, width: Int, height: Int): EditedMediaItem {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(path, bounds)
        val iw = bounds.outWidth
        val ih = bounds.outHeight
        val effects = mutableListOf<Effect>()
        val frameRatio = width.toFloat() / height
        val ratio = if (iw > 0 && ih > 0) iw.toFloat() / ih else 1f
        if (abs(ratio / frameRatio - 1f) < 0.03f) {
            effects.add(
                Presentation.createForWidthAndHeight(width, height, Presentation.LAYOUT_SCALE_TO_FIT_WITH_CROP),
            )
        } else {
            // The size the picture has inside the frame, whole.
            var fw = width
            var fh = height
            if (ratio < frameRatio) fw = even(height * ratio) else fh = even(width / ratio)
            effects.add(Presentation.createForWidthAndHeight(fw, fh, Presentation.LAYOUT_SCALE_TO_FIT))
            // Makes the frame frame-sized, the picture sharp in the middle.
            effects.add(
                GaussianBlurWithFrameOverlaid(
                    20f,
                    fw.toFloat() / width,
                    fh.toFloat() / height,
                ),
            )
            // Exactly the frame's size (the line above may be a pixel off).
            effects.add(Presentation.createForWidthAndHeight(width, height, Presentation.LAYOUT_STRETCH_TO_FIT))
        }
        val media = MediaItem.Builder()
            .setUri(Uri.fromFile(File(path)))
            .setMimeType(mimeOf(path))
            .build()
        return EditedMediaItem.Builder(media)
            .setDurationUs(max(durationUs, 1))
            .setFrameRate(30)
            .setEffects(Effects(listOf<AudioProcessor>(), effects))
            .build()
    }

    private fun black(durationUs: Long, width: Int, height: Int): EditedMediaItem {
        val file = File(context.cacheDir, "sonda_negro.png")
        if (!file.exists()) {
            val bmp = Bitmap.createBitmap(16, 16, Bitmap.Config.ARGB_8888)
            bmp.eraseColor(android.graphics.Color.BLACK)
            FileOutputStream(file).use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
            bmp.recycle()
        }
        val media = MediaItem.Builder()
            .setUri(Uri.fromFile(file))
            .setMimeType(MimeTypes.IMAGE_PNG)
            .build()
        return EditedMediaItem.Builder(media)
            .setDurationUs(max(durationUs, 1))
            .setFrameRate(30)
            .setEffects(
                Effects(
                    listOf<AudioProcessor>(),
                    listOf<Effect>(
                        Presentation.createForWidthAndHeight(width, height, Presentation.LAYOUT_STRETCH_TO_FIT),
                    ),
                ),
            )
            .build()
    }

    private fun weightAt(job: Job, timeUs: Long): Float {
        val wts = job.weights
        if (wts.isEmpty() || job.stepUs <= 0) return 0f
        val x = timeUs.toDouble() / job.stepUs
        val i = x.toInt().coerceIn(0, wts.size - 1)
        val j = min(i + 1, wts.size - 1)
        val f = (x - i).toFloat().coerceIn(0f, 1f)
        return wts[i] + (wts[j] - wts[i]) * f
    }

    private fun even(v: Float): Int = max(2, (v / 2).roundToInt() * 2)

    private fun mimeOf(path: String): String {
        val p = path.lowercase()
        return when {
            p.endsWith(".png") -> MimeTypes.IMAGE_PNG
            p.endsWith(".webp") -> MimeTypes.IMAGE_WEBP
            p.endsWith(".bmp") -> MimeTypes.IMAGE_BMP
            p.endsWith(".heic") -> MimeTypes.IMAGE_HEIC
            p.endsWith(".heif") -> MimeTypes.IMAGE_HEIF
            else -> MimeTypes.IMAGE_JPEG
        }
    }

    /** Sound at 256 kbps instead of the encoder's default 128. */
    private class AacBitrate(private val inner: Codec.EncoderFactory) : Codec.EncoderFactory {
        override fun createForAudioEncoding(format: Format): Codec =
            inner.createForAudioEncoding(format.buildUpon().setAverageBitrate(256_000).build())

        override fun createForVideoEncoding(format: Format): Codec =
            inner.createForVideoEncoding(format)

        override fun audioNeedsEncoding(): Boolean = inner.audioNeedsEncoding()

        override fun videoNeedsEncoding(): Boolean = inner.videoNeedsEncoding()
    }
}
