package com.executor.studio

import android.content.ContentValues
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.SurfaceTexture
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.MediaMuxer
import android.media.MediaScannerConnection
import android.net.Uri
import android.opengl.EGL14
import android.opengl.EGLExt
import android.opengl.GLES11Ext
import android.opengl.GLES20
import android.opengl.GLUtils
import android.opengl.Matrix
import android.os.Handler
import android.os.HandlerThread
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.util.Log
import android.view.Surface
import java.io.BufferedOutputStream
import java.io.DataOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.util.concurrent.TimeUnit
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

private fun normalizeLayout(layout: String): String = when (layout) {
    "full" -> "fullscreen"
    "pip_circle" -> "pip-circle"
    "split_left" -> "split-left"
    "split_right" -> "split-right"
    "split_top" -> "split-top"
    "split_bottom" -> "split-bottom"
    else -> layout
}

internal class VideoExporter(
    private val context: Context,
    private val onProgress: (Double) -> Unit,
) {
    private data class Clip(
        val data: Map<*, *>,
        val type: String,
        val start: Double,
        val end: Double,
        val inPoint: Double,
        val speed: Double,
        val path: String,
    ) {
        data class AnimationTransform(
            val scale: Double,
            val opacity: Double,
            val dx: Double,
            val dy: Double,
            val rotation: Double,
        )

        val duration get() = end - start
        fun number(key: String, default: Double) = (data[key] as? Number)?.toDouble() ?: default
        fun string(key: String, default: String = "") = data[key] as? String ?: default
        fun bool(key: String, default: Boolean = false) = data[key] as? Boolean ?: default
        fun sourceTimeAt(time: Double): Double {
            val elapsed = (time - start).coerceIn(0.0, duration)
            val points = (data["speedCurve"] as? List<*>)?.mapNotNull { item ->
                val point = item as? Map<*, *> ?: return@mapNotNull null
                val pointTime = (point["time"] as? Number)?.toDouble() ?: return@mapNotNull null
                val value = (point["value"] as? Number)?.toDouble() ?: return@mapNotNull null
                if (!pointTime.isFinite() || !value.isFinite() || value <= 0.0) null
                else pointTime.coerceIn(0.0, duration) to value
            }?.sortedBy { it.first } ?: emptyList()
            if (points.isEmpty()) return inPoint + elapsed * speed

            var sourceOffset = 0.0
            var previousTime = 0.0
            var previousSpeed = speed
            for ((pointTime, pointSpeed) in points) {
                if (pointTime <= previousTime) {
                    previousSpeed = pointSpeed
                    continue
                }
                val segmentEnd = minOf(elapsed, pointTime)
                val progress = (segmentEnd - previousTime) / (pointTime - previousTime)
                val endSpeed = previousSpeed + (pointSpeed - previousSpeed) * progress
                sourceOffset += (previousSpeed + endSpeed) * 0.5 * (segmentEnd - previousTime)
                if (elapsed <= pointTime) return inPoint + sourceOffset
                previousTime = pointTime
                previousSpeed = pointSpeed
            }
            if (elapsed > previousTime) sourceOffset += (elapsed - previousTime) * previousSpeed
            return inPoint + sourceOffset
        }

        fun animationTransform(time: Double): AnimationTransform {
            val elapsed = (time - start).coerceIn(0.0, duration)
            val animDuration = number("animDuration", 0.5).coerceAtLeast(0.01)
            var scale = 1.0
            var opacity = 1.0
            var dx = 0.0
            var dy = 0.0
            var rotation = 0.0

            fun apply(name: String, progress: Double) {
                val p = progress.coerceIn(0.0, 1.0)
                val key = name.lowercase()
                if (key.contains("fade") || key.contains("appear") ||
                    key.contains("vanish") || key.contains("flash")
                ) {
                    opacity *= p
                }
                if (key.contains("zoom") || key.contains("pop") || key.contains("scale") ||
                    key.contains("bounce") || key.contains("snap")
                ) {
                    scale *= 0.72 + 0.28 * p
                }
                if (key.contains("left")) dx -= (1.0 - p) * 0.22
                if (key.contains("right")) dx += (1.0 - p) * 0.22
                if (key.contains("up")) dy -= (1.0 - p) * 0.22
                if (key.contains("down")) dy += (1.0 - p) * 0.22
                if (key.contains("spin") || key.contains("rotate") ||
                    key.contains("tilt") || key.contains("flip")
                ) {
                    rotation += (1.0 - p) * 0.15
                }
            }

            val inAnimation = string("inAnimation")
            if (inAnimation.isNotEmpty() && elapsed < animDuration) {
                val t = (elapsed / animDuration).coerceIn(0.0, 1.0)
                apply(inAnimation, 1.0 - (1.0 - t) * (1.0 - t) * (1.0 - t))
            }
            val remaining = end - time
            val outAnimation = string("outAnimation")
            if (outAnimation.isNotEmpty() && remaining < animDuration) {
                val t = (remaining / animDuration).coerceIn(0.0, 1.0)
                apply(outAnimation, t * t * t)
            }
            val combo = string("comboAnimation").lowercase()
            if (combo.isNotEmpty()) {
                val wave = (sin(elapsed / animDuration * Math.PI * 2.0) + 1.0) / 2.0
                if (combo.contains("fade") || combo.contains("flash") ||
                    combo.contains("glitch") || combo.contains("pulse")
                ) {
                    opacity *= 0.82 + wave * 0.18
                }
                if (combo.contains("zoom") || combo.contains("pop") ||
                    combo.contains("scale") || combo.contains("bounce") ||
                    combo.contains("pulse")
                ) {
                    scale *= 0.97 + wave * 0.06
                }
                if (combo.contains("shake") || combo.contains("wobble") ||
                    combo.contains("earthquake")
                ) {
                    dx += sin(elapsed * 24.0) * 0.008
                }
                if (combo.contains("spin") || combo.contains("rotate") || combo.contains("tilt")) {
                    rotation += sin(elapsed * 4.0) * 0.04
                }
            }
            return AnimationTransform(scale, opacity, dx, dy, rotation)
        }
    }

    private data class AudioPcm(
        val clip: Clip,
        val file: File,
        val frames: Long,
        val volumeKeyframes: List<VolumeKeyframe>,
    )
    private data class VolumeKeyframe(val time: Double, val value: Double, val easing: String)
    private data class VideoMuxState(var track: Int = -1, var started: Boolean = false)

    private fun Clip.transitionName(): String =
        string("xfadeName").ifBlank { string("transition", "cut") }.lowercase()

    fun export(config: Map<String, Any?>): String {
        val width = (config["width"] as? Number)?.toInt() ?: 1920
        val height = (config["height"] as? Number)?.toInt() ?: 1080
        val fps = (config["fps"] as? Number)?.toInt() ?: 30
        val bitrate = (config["bitrateBps"] as? Number)?.toInt() ?: 15_000_000
        val codec = config["codec"] as? String ?: "h264"
        require(width >= 2 && height >= 2 && width % 2 == 0 && height % 2 == 0 && fps in 1..120 && bitrate > 0) {
            "Export dimensions must be positive even numbers, with a frame rate from 1 to 120 and positive bitrate."
        }
        val aspectRatio = config["aspectRatio"] as? String
        if (aspectRatio != null) {
            require(aspectRatio in setOf("16:9", "9:16", "1:1", "4:5", "21:9")) {
                "Unsupported export aspect ratio: $aspectRatio."
            }
            val components = aspectRatio.split(':')
            val ratioWidth = components.getOrNull(0)?.toIntOrNull() ?: 0
            val ratioHeight = components.getOrNull(1)?.toIntOrNull() ?: 0
            require(ratioWidth > 0 && ratioHeight > 0 &&
                width.toLong() * ratioHeight == height.toLong() * ratioWidth
            ) {
                "Export dimensions do not match the requested $aspectRatio aspect ratio."
            }
        }
        require(codec == "h264" || codec == "h265") { "Unsupported export codec: $codec" }
        onProgress(0.0)
        val input = config["clips"] as? List<*> ?: emptyList<Any?>()
        val clips = input.mapNotNull { item ->
            val map = item as? Map<*, *> ?: return@mapNotNull null
            val type = map["trackType"] as? String ?: return@mapNotNull null
            if (type !in setOf("aroll", "broll", "image", "adj", "bgm", "sfx", "text")) return@mapNotNull null
            val start = (map["start"] as? Number)?.toDouble() ?: 0.0
            val end = (map["end"] as? Number)?.toDouble() ?: 0.0
            val inPoint = (map["inPoint"] as? Number)?.toDouble() ?: 0.0
            val speed = (map["speed"] as? Number)?.toDouble() ?: 1.0
            require(start >= 0.0 && end > start && inPoint >= 0.0 && speed > 0.0) {
                "Timeline clip '${map["label"] ?: map["id"] ?: "?"}' has an invalid range, in-point, or speed."
            }
            val path = map["mediaUri"] as? String ?: ""
            val layout = normalizeLayout(map["layout"] as? String ?: "fullscreen")
            require(type !in setOf("aroll", "broll", "image") || layout in setOf(
                "fullscreen", "pip", "pip-circle", "split-left", "split-right", "split-top", "split-bottom",
            )) { "Unsupported video layout '${map["layout"]}'." }
            Clip(map, type, start, end, inPoint, speed, path)
        }.sortedWith(compareBy<Clip> { it.start }.thenBy { if (it.type == "aroll" || it.type == "image") 0 else 1 })
        require(clips.isNotEmpty()) { "There are no timeline clips to export." }
        val duration = clips.maxOf { it.end }
        val frameCount = ceil(duration * fps).toLong().coerceAtLeast(1)
        require(frameCount <= Int.MAX_VALUE) { "The timeline is too long to export on this device." }
        val videoClips = clips.filter { it.type == "aroll" || it.type == "broll" || it.type == "image" }
            .filter { isLocalMediaSource(it.path) }
            .sortedWith(compareBy<Clip> { if (it.type == "aroll" || it.type == "image") 0 else 1 }.thenBy { it.start })
        val audioClips = clips.filter { it.type in setOf("aroll", "broll", "bgm", "sfx") }
            .filter { isLocalMediaSource(it.path) }
        val workDir = File(context.cacheDir, "executer-export-${System.nanoTime()}").apply {
            check(mkdirs()) { "Unable to create export workspace." }
        }
        val videoFile = File(workDir, "video.mp4")
        val audioFile = File(workDir, "audio.mp4")
        val outputFile = File(workDir, "output.mp4")
        val suppliedAudioPath = config["masterAudioPath"] as? String
        val suppliedAudio = suppliedAudioPath?.takeIf { it.isNotBlank() }?.let { File(it) }
        try {
            require(suppliedAudio == null || suppliedAudio.isFile) {
                "The supplied mixed audio file does not exist: $suppliedAudioPath"
            }
            val luts = mutableMapOf<String, CubeLut>()
            for (path in clips.map { it.string("lutPath") }.distinct()) {
                if (path.isBlank() || path.equals("none", ignoreCase = true) ||
                    path.startsWith("builtin://", ignoreCase = true)) continue
                val file = File(path)
                if (!file.isFile || !file.exists() || !file.canRead()) {
                    Log.w("VideoExporter", "Ignoring unavailable LUT file: $path")
                    continue
                }
                try {
                    luts[path] = CubeLut.load(path)
                } catch (error: Exception) {
                    Log.w("VideoExporter", "Ignoring invalid LUT file: $path", error)
                }
            }
            encodeVideo(videoFile, videoClips, clips, luts, width, height, fps, bitrate, codec, frameCount)
            onProgress(0.82)
            if (suppliedAudio == null) {
                val decodedAudio = mutableListOf<AudioPcm>()
                for ((index, clip) in audioClips.withIndex()) {
                    if (!clip.bool("muted") && clip.number("volume", 1.0) > 0.0) {
                        val pcm = File(workDir, "audio-$index.pcm")
                        val frames = decodeAudio(clip, pcm)
                        if (frames > 0) decodedAudio += AudioPcm(clip, pcm, frames, parseVolumeKeyframes(clip))
                    }
                    onProgress(0.82 + 0.06 * (index + 1).toDouble() / max(1, audioClips.size))
                }
                if (decodedAudio.isNotEmpty()) {
                    encodeMixedAudio(audioFile, decodedAudio, duration)
                }
            }
            mergeTracks(videoFile, suppliedAudio ?: audioFile.takeIf { it.exists() }, outputFile)
            onProgress(0.96)
            val published = publish(outputFile, config["outputPath"] as? String)
            onProgress(1.0)
            return published
        } finally {
            workDir.deleteRecursively()
        }
    }

    private fun encodeVideo(
        output: File,
        videos: List<Clip>,
        allClips: List<Clip>,
        luts: Map<String, CubeLut>,
        width: Int,
        height: Int,
        fps: Int,
        bitrate: Int,
        codec: String,
        frameCount: Long,
    ) {
        val mime = if (codec == "h265") MediaFormat.MIMETYPE_VIDEO_HEVC else MediaFormat.MIMETYPE_VIDEO_AVC
        val w = width
        val h = height
        val format = MediaFormat.createVideoFormat(mime, w, h).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_BIT_RATE, bitrate)
            setInteger(MediaFormat.KEY_FRAME_RATE, fps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 2)
        }
        val encoder = MediaCodec.createEncoderByType(mime)
        var muxer: MediaMuxer? = null
        var compositor: GlesCompositor? = null
        val decoderByClip = HashMap<Clip, GpuVideoDecoder>()
        try {
            encoder.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            val surface = encoder.createInputSurface()
            encoder.start()
            val renderer = GlesCompositor(surface, w, h, luts)
            compositor = renderer
            muxer = MediaMuxer(output.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            val muxState = VideoMuxState()
            val overlay = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
            val overlayCanvas = Canvas(overlay)
            try {
                var renderedARollFrames = 0L
                for (frame in 0 until frameCount) {
                    val time = frame.toDouble() / fps
                    renderer.beginFrame()
                    decoderByClip.keys.filter { it.end <= time }.toList().forEach { ended ->
                        decoderByClip.remove(ended)?.close()
                    }
                    val active = videos.filter { time >= it.start && time < it.end }
                    for (clip in active) {
                        val sourceTime = clip.sourceTimeAt(time)
                        val decoder = decoderByClip.getOrPut(clip) {
                            GpuVideoDecoder(
                                clip,
                                renderer.createExternalTexture(),
                                renderer.createBitmapTexture(),
                                w,
                                h,
                            )
                        }
                        if (decoder.renderAt((sourceTime * 1_000_000).toLong())) {
                            renderer.drawVideo(decoder, clip, time)
                            if (clip.type == "aroll") renderedARollFrames++
                        }
                    }
                    val adjustments = allClips.filter { it.type == "adj" && time >= it.start && time < it.end }
                    for (adjustment in adjustments) renderer.applyAdjustment(adjustment)
                    overlay.eraseColor(Color.TRANSPARENT)
                    drawTexts(overlayCanvas, allClips, time, w, h)
                    drawTransitionOverlays(overlayCanvas, active, time, w, h)
                    val letterboxRatio = active
                        .mapNotNull { (it.data["letterboxRatio"] as? Number)?.toDouble() }
                        .filter { it > 0.0 }
                        .maxOrNull() ?: 0.0
                    if (letterboxRatio > 0.0) {
                        drawLetterboxBars(overlayCanvas, w, h, letterboxRatio)
                    }
                    renderer.drawOverlay(overlay)
                    renderer.finish(frame * 1_000_000L / fps)
                    drainVideoEncoder(encoder, muxer, muxState, endOfStream = false)
                    onProgress(0.82 * (frame + 1).toDouble() / frameCount)
                }
                if (allClips.any { it.type == "aroll" } && renderedARollFrames == 0L) {
                    val message = "No A-roll video frames could be decoded for export."
                    Log.e("VideoExporter", message)
                    throw IllegalStateException(message)
                }
            } finally {
                overlay.recycle()
            }
            drainVideoEncoder(encoder, muxer, muxState, endOfStream = true)
            check(muxState.started) { "The video encoder did not produce an MP4 track." }
            muxer.stop()
        } finally {
            decoderByClip.values.toList().asReversed().forEach { try { it.close() } catch (_: Exception) {} }
            try { compositor?.release() } catch (_: Exception) {}
            try { encoder.stop() } catch (_: Exception) {}
            try { encoder.release() } catch (_: Exception) {}
            try { muxer?.release() } catch (_: Exception) {}
        }
    }

    private fun drainVideoEncoder(
        encoder: MediaCodec,
        muxer: MediaMuxer,
        state: VideoMuxState,
        endOfStream: Boolean,
    ) {
        if (endOfStream) encoder.signalEndOfInputStream()
        val info = MediaCodec.BufferInfo()
        while (true) {
            val index = encoder.dequeueOutputBuffer(info, 10_000)
            when {
                index == MediaCodec.INFO_TRY_AGAIN_LATER -> {
                    if (!endOfStream) return
                }
                index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    check(!state.started) { "Video encoder format changed more than once." }
                    state.track = muxer.addTrack(encoder.outputFormat)
                    muxer.start()
                    state.started = true
                }
                index >= 0 -> {
                    val buffer = encoder.getOutputBuffer(index)
                    if (buffer != null && info.size > 0 && (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0) {
                        check(state.started && state.track >= 0) { "Video encoder produced data before its format." }
                        buffer.position(info.offset)
                        buffer.limit(info.offset + info.size)
                        muxer.writeSampleData(state.track, buffer, info)
                    }
                    val eos = (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0
                    encoder.releaseOutputBuffer(index, false)
                    if (eos) return
                }
            }
        }
    }

    private fun drawTransitionOverlays(canvas: Canvas, active: List<Clip>, time: Double, width: Int, height: Int) {
        for (clip in active) {
            val name = clip.transitionName()
            val flash = name.contains("flash") || name.contains("flare") || name.contains("overexpose") ||
                name.contains("light_leak") || name.contains("strobe")
            val glitch = name.contains("glitch") || name.contains("tear") || name.contains("tracking") ||
                name.contains("rgb") || name.contains("static") || name.contains("signal") ||
                name.contains("mosh") || name.contains("chromatic")
            if (!flash && !glitch) continue
            val d = clip.number("transitionDuration", 0.5).coerceAtLeast(0.01)
            val p = ((time - clip.start) / d).coerceIn(0.0, 1.0)
            if (flash) {
                val a = ((1.0 - p) * 0.65).toInt().coerceIn(0, 180)
                canvas.drawColor(Color.argb(a, 255, 255, 255))
            } else {
                val paint = Paint()
                paint.color = Color.argb(110, 0, 220, 255)
                val bandHeight = max(2, height / 35)
                val offset = ((time * 73).toInt() % max(1, height))
                canvas.drawRect(0f, offset.toFloat(), width * 0.82f, (offset + bandHeight).toFloat(), paint)
                paint.color = Color.argb(90, 255, 0, 80)
                canvas.drawRect(width * 0.13f, (offset + bandHeight).toFloat(), width.toFloat(), (offset + 2 * bandHeight).toFloat(), paint)
            }
        }
    }

    private fun drawTexts(canvas: Canvas, clips: List<Clip>, time: Double, width: Int, height: Int) {
        for (clip in clips) {
            if (clip.type != "text" || time < clip.start || time >= clip.end) continue
            val text = clip.string("textContent", clip.string("label"))
            if (text.isBlank()) continue
            val animation = clip.animationTransform(time)
            val opacity = (clip.number("opacity", 1.0).coerceIn(0.0, 1.0) * animation.opacity)
                .coerceIn(0.0, 1.0)
            val id = clip.string("textStyleId")
            val styleIndex = ((id.substringAfterLast('_').toIntOrNull() ?: 1) - 1).coerceIn(0, 104)
            val styleRound = styleIndex / 25
            val styleSlot = styleIndex % 25
            val styleCategory = styleSlot / 5
            val colors = intArrayOf(
                0xffffffff.toInt(), 0xffffd54f.toInt(), 0xff00e5ff.toInt(), 0xffff4081.toInt(),
                0xff69f0ae.toInt(), 0xffff6e40.toInt(), 0xffb388ff.toInt(), 0xffff5252.toInt(),
                0xff40c4ff.toInt(), 0xffeeff41.toInt(),
            )
            val styleColor = colors[(styleSlot + styleRound) % colors.size]
            val color = if (styleCategory == 4) Color.WHITE else styleColor
            val uppercase = styleCategory == 0 || styleCategory == 4
            val display = if (uppercase) text.uppercase() else text
            val fontIndex = clip.string("fontId").substringAfterLast('_').toIntOrNull() ?: 1
            val fontFamily = when (fontIndex) {
                in 36..51 -> "serif"
                in 68..83 -> "casual"
                in 84..103 -> "monospace"
                else -> "sans-serif"
            }
            val bold = fontIndex in 19..35 || styleCategory == 0 || styleCategory == 4
            val fontSizeRatio = clip.number("fontSizeRatio", 0.055).coerceIn(0.005, 0.5)
            val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                textAlign = Paint.Align.CENTER
                textSize = height * fontSizeRatio.toFloat()
                typeface = android.graphics.Typeface.create(
                    fontFamily,
                    if (bold) android.graphics.Typeface.BOLD else android.graphics.Typeface.NORMAL,
                )
                alpha = (opacity * 255).toInt().coerceIn(0, 255)
                letterSpacing = if (styleCategory == 3) 0.06f else 0.016f
            }
            val lines = display.split('\n')
            val lineHeight = paint.textSize * 1.2f
            val x = width * clip.number("textX", 0.5 + clip.number("posX", 0.0))
                .coerceIn(0.0, 1.0).toFloat()
            val centerY = height * clip.number("textY", 0.78 + clip.number("posY", 0.0))
                .coerceIn(0.0, 1.0).toFloat()
            val totalHeight = lines.size * lineHeight
            var y = centerY - totalHeight / 2 - paint.ascent()
            val paddingX = paint.textSize * (10f / 14f)
            val paddingY = paint.textSize * (4f / 14f)
            val background = when (styleCategory) {
                2 -> 0x88000000.toInt()
                4 -> (styleColor and 0x00ffffff) or 0xd9000000.toInt()
                else -> Color.argb((0.65f * 255).toInt(), 0, 0, 0)
            }
            val maxWidth = lines.maxOf { paint.measureText(it) } + paddingX * 2
            val backgroundPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                this.color = background
                alpha = (Color.alpha(background) * opacity).toInt().coerceIn(0, 255)
            }
            val transformScale = (clip.number("scale", 1.0) * animation.scale).coerceIn(0.05, 5.0).toFloat()
            canvas.save()
            canvas.translate(
                (animation.dx * width).toFloat(),
                (animation.dy * height).toFloat(),
            )
            canvas.rotate(
                (clip.number("rotation", 0.0) + animation.rotation).toFloat() * (180f / Math.PI.toFloat()),
                x,
                centerY,
            )
            canvas.scale(transformScale, transformScale, x, centerY)
            canvas.drawRoundRect(
                RectF(
                    x - maxWidth / 2,
                    centerY - totalHeight / 2 - paddingY,
                    x + maxWidth / 2,
                    centerY + totalHeight / 2 + paddingY,
                ),
                paint.textSize * (6f / 14f),
                paint.textSize * (6f / 14f),
                backgroundPaint,
            )
            for (line in lines) {
                if (styleCategory == 1) {
                    paint.setShadowLayer(paint.textSize * 0.22f, 0f, 0f, styleColor)
                    paint.color = color
                    canvas.drawText(line, x, y, paint)
                    paint.clearShadowLayer()
                }
                if (styleCategory == 0 || styleCategory == 2) {
                    paint.style = Paint.Style.STROKE
                    paint.strokeWidth = paint.textSize * 0.12f
                    paint.color = Color.BLACK
                    canvas.drawText(line, x, y, paint)
                }
                paint.style = Paint.Style.FILL
                paint.color = color
                canvas.drawText(line, x, y, paint)
                y += lineHeight
            }
            canvas.restore()
        }
    }

    private class CubeLut(
        val size: Int,
        private val values: FloatArray,
        val domainMin: FloatArray,
        val domainMax: FloatArray,
    ) {
        fun toBitmap(): Bitmap {
            val atlas = Bitmap.createBitmap(size * size, size, Bitmap.Config.ARGB_8888)
            val pixels = IntArray(size * size * size)
            for (blue in 0 until size) {
                for (green in 0 until size) {
                    for (red in 0 until size) {
                        val source = ((blue * size + green) * size + red) * 3
                        val target = green * size * size + blue * size + red
                        pixels[target] = Color.rgb(
                            (values[source].coerceIn(0f, 1f) * 255).toInt(),
                            (values[source + 1].coerceIn(0f, 1f) * 255).toInt(),
                            (values[source + 2].coerceIn(0f, 1f) * 255).toInt(),
                        )
                    }
                }
            }
            atlas.setPixels(pixels, 0, size * size, 0, 0, size * size, size)
            return atlas
        }

        companion object {
            fun load(path: String): CubeLut {
                val file = File(path)
                require(file.isFile && file.canRead()) { "LUT file not found or unreadable: $path" }
                var size = 0
                var domainMin = floatArrayOf(0f, 0f, 0f)
                var domainMax = floatArrayOf(1f, 1f, 1f)
                val rows = mutableListOf<FloatArray>()
                file.forEachLine { raw ->
                    val line = raw.substringBefore('#').trim()
                    if (line.isEmpty() || line.startsWith("TITLE")) return@forEachLine
                    val parts = line.split(Regex("\\s+"))
                    when (parts.first()) {
                        "LUT_1D_SIZE" -> error("One-dimensional .cube LUTs are not supported: $path")
                        "LUT_3D_SIZE" -> size = parts.getOrNull(1)?.toIntOrNull() ?: 0
                        "DOMAIN_MIN" -> {
                            domainMin = parts.drop(1).mapNotNull { it.toFloatOrNull() }.toFloatArray()
                            require(domainMin.size == 3) { "Invalid DOMAIN_MIN in .cube LUT: $path" }
                        }
                        "DOMAIN_MAX" -> {
                            domainMax = parts.drop(1).mapNotNull { it.toFloatOrNull() }.toFloatArray()
                            require(domainMax.size == 3) { "Invalid DOMAIN_MAX in .cube LUT: $path" }
                        }
                        else -> {
                            val values = parts.mapNotNull { it.toFloatOrNull() }
                            if (values.size == 3) rows.add(values.toFloatArray())
                        }
                    }
                }
                require(size in 2..64 && rows.size == size * size * size) {
                    "Invalid .cube LUT (expected a complete 3D table): $path"
                }
                require((0..2).all { domainMax[it] > domainMin[it] }) { "Invalid .cube LUT domain: $path" }
                return CubeLut(
                    size,
                    FloatArray(rows.size * 3).also { out ->
                        rows.forEachIndexed { index, rgb -> System.arraycopy(rgb, 0, out, index * 3, 3) }
                    },
                    domainMin,
                    domainMax,
                )
            }
        }
    }

    private fun setExtractorSource(extractor: MediaExtractor, source: String): android.os.ParcelFileDescriptor? {
        val uri = Uri.parse(source)
        if (uri.scheme == "content") {
            val descriptor = context.contentResolver.openFileDescriptor(uri, "r")
                ?: error("Unable to open media URI: $source")
            try {
                extractor.setDataSource(descriptor.fileDescriptor)
                return descriptor
            } catch (error: Exception) {
                descriptor.close()
                throw error
            }
        }
        extractor.setDataSource(if (uri.scheme == "file") uri.path ?: source else source)
        return null
    }

    private fun isLocalMediaSource(source: String): Boolean {
        if (source.isBlank()) return false
        val uri = Uri.parse(source)
        return when (uri.scheme) {
            "content" -> context.contentResolver.openFileDescriptor(uri, "r")?.use { true } ?: false
            "file" -> File(uri.path ?: "").isFile
            null, "" -> File(source).isFile
            else -> false
        }
    }

    private fun readVideoRotation(source: String): Int {
        val retriever = MediaMetadataRetriever()
        try {
            val uri = Uri.parse(source)
            when (uri.scheme) {
                "content" -> retriever.setDataSource(context, uri)
                "file" -> retriever.setDataSource(uri.path ?: source)
                else -> retriever.setDataSource(source)
            }
            return retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)
                ?.toIntOrNull() ?: 0
        } catch (error: Exception) {
            Log.w("VideoExporter", "Unable to read video rotation metadata for $source.", error)
            return 0
        } finally {
            try {
                retriever.release()
            } catch (_: Exception) {
            }
        }
    }

    private fun normalizeVideoRotation(degrees: Int): Int {
        val normalized = ((degrees % 360) + 360) % 360
        return normalized.takeIf { it == 90 || it == 180 || it == 270 } ?: 0
    }

    private inner class GpuVideoDecoder(
        private val clip: Clip,
        val textureId: Int,
        val bitmapTextureId: Int,
        private val outputWidth: Int,
        private val outputHeight: Int,
    ) : AutoCloseable {
        private val extractor = MediaExtractor()
        private var descriptor: android.os.ParcelFileDescriptor? = null
        private var decoder: MediaCodec? = null
        private var outputSurface: Surface? = null
        private var texture: SurfaceTexture? = null
        private var retriever: MediaMetadataRetriever? = null
        private var bitmapFrame: Bitmap? = null
        private var staticImage = false
        var bitmapTextureUploaded = false
            private set
        private val callbackThread = HandlerThread("executer-frame-${clip.start.toLong()}").apply { start() }
        private val frameLock = Object()
        private var frameAvailable = false
        private var decodedFrameCount = 0L
        private val eglThread = Thread.currentThread()
        var usingBitmapFallback = false
            private set
        var rotationDegrees: Int = 0
            private set
        private var inputDone = false
        private var outputDone = false
        private var pendingIndex = -1
        private var pendingTimeUs = 0L
        private var pendingFlags = 0
        private var currentTimeUs = Long.MIN_VALUE
        private var previousTargetUs = Long.MIN_VALUE
        private var firstFrameDeadlineNs = 0L
        private val requestedSourceStartUs = (clip.inPoint * 1_000_000).toLong()
        private val requestedSourceSpanUs = (clip.duration * clip.speed * 1_000_000).toLong()
        private var sourceDurationUs = Long.MAX_VALUE
        private var sourceStartUs = requestedSourceStartUs
        private var sourceEndUs = requestedSourceStartUs + requestedSourceSpanUs
        private var sourceStartWasClamped = false
        val textureMatrix = FloatArray(16).apply { Matrix.setIdentityM(this, 0) }
        var videoWidth: Int = 0
            private set
        var videoHeight: Int = 0
            private set

        init {
            try {
                val extension = clip.path.substringBefore('?').substringAfterLast('.', "").lowercase()
                if (extension in setOf("jpg", "jpeg", "png", "webp", "bmp", "gif")) {
                    val uri = Uri.parse(clip.path)
                    val bitmap = decodeStillImage(uri)
                        ?: error("Unable to decode image '${clip.string("label", clip.path)}'.")
                    staticImage = true
                    usingBitmapFallback = true
                    bitmapFrame = bitmap
                    videoWidth = bitmap.width
                    videoHeight = bitmap.height
                    rotationDegrees = 0
                    sourceDurationUs = (clip.duration * clip.speed * 1_000_000).toLong()
                    sourceEndUs = sourceDurationUs
                } else {
                    descriptor = setExtractorSource(extractor, clip.path)
                    var videoTrack = -1
                    for (i in 0 until extractor.trackCount) {
                        if (extractor.getTrackFormat(i).getString(MediaFormat.KEY_MIME)?.startsWith("video/") == true) {
                            videoTrack = i
                            break
                        }
                    }
                    require(videoTrack >= 0) { "Video clip '${clip.string("label", clip.path)}' has no video track." }
                    val format = extractor.getTrackFormat(videoTrack)
                    val mime = format.getString(MediaFormat.KEY_MIME)
                        ?: error("Video clip '${clip.string("label", clip.path)}' has no decoder MIME type.")
                    val sourceDurationUs = if (format.containsKey(MediaFormat.KEY_DURATION)) {
                        format.getLong(MediaFormat.KEY_DURATION)
                    } else Long.MAX_VALUE
                    this.sourceDurationUs = sourceDurationUs.coerceAtLeast(0L)
                    val maxSourceTimeUs = (this.sourceDurationUs - 1_000L).coerceAtLeast(0L)
                    sourceStartUs = requestedSourceStartUs.coerceIn(0L, maxSourceTimeUs)
                    sourceStartWasClamped = requestedSourceStartUs > maxSourceTimeUs
                    val requestedEndUs = requestedSourceStartUs + requestedSourceSpanUs
                    sourceEndUs = minOf(requestedEndUs, this.sourceDurationUs)
                    extractor.selectTrack(videoTrack)
                    extractor.seekTo(sourceStartUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
                    videoWidth = format.getInteger(MediaFormat.KEY_WIDTH)
                    videoHeight = format.getInteger(MediaFormat.KEY_HEIGHT)
                    val formatRotation = if (format.containsKey(MediaFormat.KEY_ROTATION)) {
                        format.getInteger(MediaFormat.KEY_ROTATION)
                    } else {
                        0
                    }
                    val metadataRotation = readVideoRotation(clip.path)
                    rotationDegrees = normalizeVideoRotation(
                        if (metadataRotation != 0) metadataRotation else formatRotation,
                    )
                    texture = SurfaceTexture(textureId).apply {
                        setDefaultBufferSize(videoWidth, videoHeight)
                        setOnFrameAvailableListener({
                            synchronized(frameLock) {
                                frameAvailable = true
                                decodedFrameCount++
                                frameLock.notifyAll()
                            }
                        }, Handler(callbackThread.looper))
                    }
                    outputSurface = Surface(texture)
                    decoder = MediaCodec.createDecoderByType(mime)
                    decoder!!.configure(format, outputSurface, null, 0)
                    decoder!!.start()
                }
            } catch (error: Exception) {
                close()
                throw error
            }
        }

        private fun decodeStillImage(uri: Uri): Bitmap? {
            fun decode(options: BitmapFactory.Options): Bitmap? = when (uri.scheme) {
                "content" -> context.contentResolver.openInputStream(uri)?.use {
                    BitmapFactory.decodeStream(it, null, options)
                }
                "file" -> BitmapFactory.decodeFile(uri.path ?: clip.path, options)
                else -> BitmapFactory.decodeFile(clip.path, options)
            }

            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            decode(bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
            var sampleSize = 1
            while (bounds.outWidth / sampleSize > outputWidth * 2 ||
                bounds.outHeight / sampleSize > outputHeight * 2
            ) {
                sampleSize *= 2
            }
            return decode(BitmapFactory.Options().apply { inSampleSize = sampleSize })
        }

        fun renderAt(targetTimeUs: Long): Boolean {
            if (staticImage) {
                currentTimeUs = targetTimeUs
                return bitmapFrame != null || bitmapTextureUploaded
            }
            val codec = decoder ?: error("Video decoder is closed.")
            val maxSourceTimeUs = (sourceDurationUs - 1_000L).coerceAtLeast(0L)
            val boundedTargetUs = targetTimeUs.coerceIn(0L, maxSourceTimeUs)
            check(Thread.currentThread() === eglThread) {
                "Video frames must be rendered on the EGL rendering thread."
            }
            if (usingBitmapFallback) return renderBitmapAt(boundedTargetUs)
            if (previousTargetUs != Long.MIN_VALUE &&
                (boundedTargetUs < previousTargetUs || boundedTargetUs - previousTargetUs > 2_000_000L)
            ) {
                resetDecoderAt(boundedTargetUs, codec)
            }
            previousTargetUs = boundedTargetUs
            if (currentTimeUs == Long.MIN_VALUE && firstFrameDeadlineNs == 0L) {
                firstFrameDeadlineNs = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(500)
            }
            var attempts = 0
            while (attempts++ < 10_000) {
                if (pendingIndex >= 0) {
                    if (pendingTimeUs > boundedTargetUs) {
                        val currentDistance = if (currentTimeUs == Long.MIN_VALUE) {
                            Long.MAX_VALUE
                        } else {
                            kotlin.math.abs(currentTimeUs - boundedTargetUs)
                        }
                        if (shouldRenderPending() &&
                            (currentTimeUs == Long.MIN_VALUE || pendingTimeUs - boundedTargetUs < currentDistance)
                        ) {
                            releasePending(codec, render = true, fallbackTimeUs = boundedTargetUs)
                        }
                        if (usingBitmapFallback) return bitmapFrame != null
                        return currentTimeUs != Long.MIN_VALUE
                    }
                    releasePending(
                        codec,
                        render = shouldRenderPending(),
                        fallbackTimeUs = boundedTargetUs,
                    )
                    if (usingBitmapFallback) return bitmapFrame != null
                    continue
                }
                if (!inputDone) queueInput(codec)
                if (outputDone) {
                    if (currentTimeUs == Long.MIN_VALUE && decodedFrameCount() == 0L) {
                        activateBitmapFallback(boundedTargetUs)
                        return bitmapFrame != null
                    }
                    return currentTimeUs != Long.MIN_VALUE
                }
                val info = MediaCodec.BufferInfo()
                val index = codec.dequeueOutputBuffer(info, 10_000)
                when {
                    index == MediaCodec.INFO_TRY_AGAIN_LATER -> {
                        if (inputDone && outputDone) {
                            if (currentTimeUs == Long.MIN_VALUE && decodedFrameCount() == 0L) {
                                activateBitmapFallback(boundedTargetUs)
                                return bitmapFrame != null
                            }
                            return currentTimeUs != Long.MIN_VALUE
                        }
                        if (currentTimeUs == Long.MIN_VALUE && decodedFrameCount() == 0L &&
                            System.nanoTime() >= firstFrameDeadlineNs
                        ) {
                            activateBitmapFallback(boundedTargetUs)
                            return bitmapFrame != null
                        }
                    }
                    index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> Unit
                    index >= 0 -> {
                        pendingIndex = index
                        pendingTimeUs = info.presentationTimeUs
                        pendingFlags = info.flags
                        if (info.size == 0 || info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) {
                            releasePending(codec, render = false)
                        } else if (pendingTimeUs > boundedTargetUs) {
                            continue
                        } else {
                            releasePending(
                                codec,
                                render = shouldRenderPending(),
                                fallbackTimeUs = boundedTargetUs,
                            )
                            if (usingBitmapFallback) return bitmapFrame != null
                        }
                    }
                }
            }
            error("Video decoder stalled while reading '${clip.string("label", clip.path)}'.")
        }

        private fun shouldRenderPending() =
            pendingTimeUs >= sourceStartUs || sourceStartWasClamped

        private fun queueInput(codec: MediaCodec) {
            val index = codec.dequeueInputBuffer(0)
            if (index < 0) return
            val buffer = codec.getInputBuffer(index)
                ?: error("Video decoder returned an empty input buffer.")
            val sampleTime = extractor.sampleTime
            if (sampleTime < 0 || sampleTime >= sourceEndUs) {
                codec.queueInputBuffer(index, 0, 0, sourceEndUs, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                inputDone = true
                return
            }
            val size = extractor.readSampleData(buffer, 0)
            if (size < 0) {
                codec.queueInputBuffer(index, 0, 0, sourceEndUs, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                inputDone = true
                return
            }
            codec.queueInputBuffer(index, 0, size, sampleTime, extractor.sampleFlags)
            extractor.advance()
        }

        private fun releasePending(codec: MediaCodec, render: Boolean, fallbackTimeUs: Long = pendingTimeUs) {
            val index = pendingIndex
            val pts = pendingTimeUs
            val flags = pendingFlags
            pendingIndex = -1
            if (render) {
                synchronized(frameLock) { frameAvailable = false }
                codec.releaseOutputBuffer(index, true)
                val timeoutNs = if (currentTimeUs == Long.MIN_VALUE) {
                    TimeUnit.MILLISECONDS.toNanos(500)
                } else {
                    TimeUnit.SECONDS.toNanos(2)
                }
                val deadline = System.nanoTime() + timeoutNs
                var receivedFrame = false
                var firstFrameTimedOut = false
                synchronized(frameLock) {
                    while (!frameAvailable && !firstFrameTimedOut) {
                        val remaining = deadline - System.nanoTime()
                        if (remaining <= 0) {
                            if (decodedFrameCount == 0L && currentTimeUs == Long.MIN_VALUE) {
                                firstFrameTimedOut = true
                            } else {
                                error(
                                    "Timed out waiting for decoded video frame at ${pts}us in '${clip.string("label", clip.path)}'.",
                                )
                            }
                        } else {
                            TimeUnit.NANOSECONDS.timedWait(frameLock, remaining)
                        }
                    }
                    if (frameAvailable) {
                        frameAvailable = false
                        receivedFrame = true
                    }
                }
                if (!receivedFrame) {
                    activateBitmapFallback(fallbackTimeUs)
                    return
                }
                check(Thread.currentThread() === eglThread) {
                    "SurfaceTexture frames must be updated on the EGL rendering thread."
                }
                val surfaceTexture = texture ?: error("Video decoder SurfaceTexture was released.")
                surfaceTexture.updateTexImage()
                surfaceTexture.getTransformMatrix(textureMatrix)
                currentTimeUs = pts
            } else {
                codec.releaseOutputBuffer(index, false)
            }
            if (flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) outputDone = true
        }

        private fun decodedFrameCount(): Long = synchronized(frameLock) { decodedFrameCount }

        private fun resetDecoderAt(targetTimeUs: Long, codec: MediaCodec) {
            if (pendingIndex >= 0) {
                codec.releaseOutputBuffer(pendingIndex, false)
                pendingIndex = -1
            }
            codec.flush()
            extractor.seekTo(targetTimeUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            synchronized(frameLock) { frameAvailable = false }
            inputDone = false
            outputDone = false
            currentTimeUs = Long.MIN_VALUE
            firstFrameDeadlineNs = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(500)
        }

        private fun activateBitmapFallback(targetTimeUs: Long) {
            usingBitmapFallback = true
            renderBitmapAt(targetTimeUs)
        }

        private fun renderBitmapAt(targetTimeUs: Long): Boolean {
            val activeRetriever = retriever ?: MediaMetadataRetriever().also { created ->
                try {
                    val uri = Uri.parse(clip.path)
                    when (uri.scheme) {
                        "content" -> created.setDataSource(context, uri)
                        "file" -> created.setDataSource(uri.path ?: clip.path)
                        else -> created.setDataSource(clip.path)
                    }
                } catch (error: Exception) {
                    created.release()
                    throw error
                }
                retriever = created
            }
            val frame = activeRetriever.getFrameAtTime(
                targetTimeUs,
                MediaMetadataRetriever.OPTION_CLOSEST,
            ) ?: error(
                "Unable to extract a fallback video frame at ${targetTimeUs}us in '${clip.string("label", clip.path)}'.",
            )
            bitmapFrame?.recycle()
            bitmapFrame = frame
            videoWidth = frame.width
            videoHeight = frame.height
            rotationDegrees = 0
            Matrix.setIdentityM(textureMatrix, 0)
            currentTimeUs = targetTimeUs
            return true
        }

        fun takeBitmapFrame(): Bitmap? {
            val frame = bitmapFrame
            bitmapFrame = null
            return frame
        }

        fun markBitmapTextureUploaded() {
            bitmapTextureUploaded = true
        }

        override fun close() {
            val codec = decoder
            if (pendingIndex >= 0 && codec != null) {
                try { codec.releaseOutputBuffer(pendingIndex, false) } catch (_: Exception) {}
                pendingIndex = -1
            }
            try { codec?.stop() } catch (_: Exception) {}
            try { codec?.release() } catch (_: Exception) {}
            decoder = null
            try { outputSurface?.release() } catch (_: Exception) {}
            outputSurface = null
            try {
                texture?.setOnFrameAvailableListener(null)
                texture?.release()
            } catch (_: Exception) {}
            texture = null
            try { extractor.release() } catch (_: Exception) {}
            try { descriptor?.close() } catch (_: Exception) {}
            descriptor = null
            try { retriever?.release() } catch (_: Exception) {}
            retriever = null
            bitmapFrame?.recycle()
            bitmapFrame = null
            callbackThread.quitSafely()
        }
    }

    private fun decodeAudio(clip: Clip, destination: File): Long {
        val uri = Uri.parse(clip.path)
        val hasLocalSource = when (uri.scheme) {
            "content" -> true
            "file" -> File(uri.path ?: "").isFile
            null, "" -> File(clip.path).isFile
            else -> false
        }
        if (!hasLocalSource) return 0L
        val extractor = MediaExtractor()
        var descriptor: android.os.ParcelFileDescriptor? = null
        var decoder: MediaCodec? = null
        var outputFrames = 0L
        try {
            descriptor = setExtractorSource(extractor, clip.path)
            var track = -1
            for (i in 0 until extractor.trackCount) {
                if (extractor.getTrackFormat(i).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true) {
                    track = i
                    break
                }
            }
            if (track < 0) {
                if (clip.type == "bgm" || clip.type == "sfx") {
                    error("Audio clip '${clip.string("label", clip.path)}' contains no audio track.")
                }
                return 0L
            }
            val sourceFormat = extractor.getTrackFormat(track)
            val mime = sourceFormat.getString(MediaFormat.KEY_MIME)
                ?: error("Audio clip '${clip.string("label", clip.path)}' has no decoder MIME type.")
            extractor.selectTrack(track)
            val sourceRate = sourceFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            val sourceChannels = sourceFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            val sourceStart = (clip.inPoint * 1_000_000).toLong()
            val sourceDurationUs = if (sourceFormat.containsKey(MediaFormat.KEY_DURATION)) {
                sourceFormat.getLong(MediaFormat.KEY_DURATION).coerceAtLeast(0L)
            } else Long.MAX_VALUE
            val requestedSourceEnd = sourceStart + (clip.duration * clip.speed * 1_000_000).toLong()
            val sourceEnd = minOf(requestedSourceEnd, sourceDurationUs)
            extractor.seekTo(minOf(sourceStart, sourceDurationUs), MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            decoder = MediaCodec.createDecoderByType(mime)
            decoder.configure(sourceFormat, null, null, 0)
            decoder.start()
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false
            var currentRate = sourceRate
            var currentChannels = sourceChannels
            var pcmEncoding = 2
            var nextTargetSample = 0.0
            var channelSamples = FloatArray(sourceChannels.coerceAtLeast(1))
            DataOutputStream(BufferedOutputStream(FileOutputStream(destination))).use { pcm ->
                while (!outputDone) {
                    if (!inputDone) {
                        val inputIndex = decoder.dequeueInputBuffer(10_000)
                        if (inputIndex >= 0) {
                            val buffer = decoder.getInputBuffer(inputIndex)!!
                            val sampleTime = extractor.sampleTime
                            if (sampleTime < 0 || sampleTime >= sourceEnd) {
                                decoder.queueInputBuffer(inputIndex, 0, 0, sourceEnd, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                                inputDone = true
                            } else {
                                val size = extractor.readSampleData(buffer, 0)
                                if (size < 0) {
                                    decoder.queueInputBuffer(inputIndex, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                                    inputDone = true
                                } else {
                                    decoder.queueInputBuffer(inputIndex, 0, size, sampleTime, extractor.sampleFlags)
                                    extractor.advance()
                                }
                            }
                        }
                    }
                    val outputIndex = decoder.dequeueOutputBuffer(info, 10_000)
                    when {
                        outputIndex == MediaCodec.INFO_TRY_AGAIN_LATER -> Unit
                        outputIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                            val outputFormat = decoder.outputFormat
                            currentRate = outputFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                            currentChannels = outputFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                            channelSamples = FloatArray(currentChannels)
                            pcmEncoding = if (Build.VERSION.SDK_INT >= 24 && outputFormat.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                                outputFormat.getInteger(MediaFormat.KEY_PCM_ENCODING)
                            } else 2
                            require(currentRate > 0 && currentChannels > 0 && pcmEncoding in setOf(2, 4)) {
                                "The audio decoder returned an unsupported PCM format."
                            }
                        }
                        outputIndex >= 0 -> {
                            if (info.size > 0) {
                                val bytes = decoder.getOutputBuffer(outputIndex)!!.order(ByteOrder.LITTLE_ENDIAN)
                                bytes.position(info.offset)
                                bytes.limit(info.offset + info.size)
                                val frameBytes = currentChannels * if (pcmEncoding == 4) 4 else 2
                                val frames = info.size / frameBytes
                                val timestamp = info.presentationTimeUs
                                for (i in 0 until frames) {
                                    if (pcmEncoding == 4) {
                                        for (channel in 0 until currentChannels) channelSamples[channel] = bytes.getFloat()
                                    } else {
                                        for (channel in 0 until currentChannels) channelSamples[channel] = bytes.short / 32768f
                                    }
                                    val sampleTime = timestamp + i * 1_000_000L / currentRate
                                    if (sampleTime < sourceStart || sampleTime >= sourceEnd) continue
                                    var left = channelSamples[0].toDouble()
                                    var right = if (currentChannels > 1) channelSamples[1].toDouble() else left
                                    if (currentChannels > 2) {
                                        val center = channelSamples[2] * 0.70710678
                                        left += center
                                        right += center
                                    }
                                    if (currentChannels > 3) {
                                        val lfe = channelSamples[3] * 0.5
                                        left += lfe
                                        right += lfe
                                    }
                                    if (currentChannels > 4) left += channelSamples[4] * 0.70710678
                                    if (currentChannels > 5) right += channelSamples[5] * 0.70710678
                                    for (channel in 6 until currentChannels) {
                                        if (channel % 2 == 0) left += channelSamples[channel] * 0.5
                                        else right += channelSamples[channel] * 0.5
                                    }
                                    val targetSample = ((sampleTime - sourceStart).toDouble() / 1_000_000 * 44_100 / clip.speed)
                                    while (nextTargetSample <= targetSample) {
                                        pcm.writeFloat(left.toFloat().coerceIn(-1f, 1f))
                                        pcm.writeFloat(right.toFloat().coerceIn(-1f, 1f))
                                        outputFrames++
                                        nextTargetSample += 1.0
                                    }
                                }
                            }
                            val eos = (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0
                            decoder.releaseOutputBuffer(outputIndex, false)
                            if (eos) outputDone = true
                        }
                    }
                }
            }
            return outputFrames
        } finally {
            try { decoder?.stop() } catch (_: Exception) {}
            try { decoder?.release() } catch (_: Exception) {}
            extractor.release()
            descriptor?.close()
            if (outputFrames == 0L) destination.delete()
        }
    }

    private fun encodeMixedAudio(output: File, sources: List<AudioPcm>, duration: Double) {
        val totalFrames = (duration * 44_100).toLong()
        val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
        val format = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, 44_100, 2).apply {
            setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
            setInteger(MediaFormat.KEY_BIT_RATE, 192_000)
            setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16_384)
        }
        val files = HashMap<AudioPcm, RandomAccessFile>()
        var muxer: MediaMuxer? = null
        try {
            sources.forEach { files[it] = RandomAccessFile(it.file, "r") }
            val outputMuxer = MediaMuxer(output.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            muxer = outputMuxer
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            codec.start()
            var muxerStarted = false
            var outputTrack = -1
            var frame = 0L
            var inputDone = false
            var outputDone = false
            val info = MediaCodec.BufferInfo()
            while (!outputDone) {
                if (!inputDone) {
                    val inputIndex = codec.dequeueInputBuffer(10_000)
                    if (inputIndex >= 0) {
                        val input = codec.getInputBuffer(inputIndex)!!
                        input.clear()
                        input.order(ByteOrder.LITTLE_ENDIAN)
                        val chunkFrames = min(1024, ((input.remaining() / 4).coerceAtLeast(1))).toInt()
                        if (frame >= totalFrames) {
                            codec.queueInputBuffer(inputIndex, 0, 0, totalFrames * 1_000_000L / 44_100, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            val count = min(chunkFrames.toLong(), totalFrames - frame).toInt()
                            val segments = HashMap<AudioPcm, Pair<Long, FloatArray>>()
                            for (source in sources) {
                                val c = source.clip
                                val chunkStartTime = frame / 44_100.0
                                val chunkEndTime = (frame + count) / 44_100.0
                                if (chunkEndTime <= c.start || chunkStartTime >= c.end) continue
                                val firstLocal = floor(frame - c.start * 44_100).toLong().coerceAtLeast(0)
                                if (source.frames <= 0L || firstLocal >= source.frames && !c.bool("loop")) continue
                                val samples = FloatArray(count * 2)
                                val file = files[source] ?: continue
                                if (c.bool("loop")) {
                                    var written = 0
                                    while (written < count) {
                                        val sourceFrame = (firstLocal + written) % source.frames
                                        val chunkSize = min(
                                            (count - written).toLong(),
                                            source.frames - sourceFrame,
                                        ).toInt()
                                        file.seek(sourceFrame * 8)
                                        repeat(chunkSize) { sample ->
                                            val index = (written + sample) * 2
                                            samples[index] = file.readFloat()
                                            samples[index + 1] = file.readFloat()
                                        }
                                        written += chunkSize
                                    }
                                } else {
                                    val available = min(
                                        count.toLong(),
                                        source.frames - firstLocal,
                                    ).toInt()
                                    file.seek(firstLocal * 8)
                                    for (sample in 0 until available) {
                                        samples[sample * 2] = file.readFloat()
                                        samples[sample * 2 + 1] = file.readFloat()
                                    }
                                }
                                segments[source] = firstLocal to samples
                            }
                            for (i in 0 until count) {
                                val timelineFrame = frame + i
                                val time = timelineFrame / 44_100.0
                                var left = 0.0
                                var right = 0.0
                                val voiceActive = sources.any { voice ->
                                    val voiceClip = voice.clip
                                    val voiceFrame = floor(timelineFrame - voiceClip.start * 44_100).toLong()
                                    (voiceClip.type == "aroll" || voiceClip.type == "broll") &&
                                        time >= voiceClip.start && time < voiceClip.end &&
                                        voiceFrame >= 0 && voiceFrame < voice.frames
                                }
                                for (source in sources) {
                                    val c = source.clip
                                    if (time < c.start || time >= c.end || c.bool("muted")) continue
                                    val segment = segments[source] ?: continue
                                    val localFrame = floor(timelineFrame - c.start * 44_100).toLong()
                                    if (localFrame < 0 || localFrame >= source.frames && !c.bool("loop")) continue
                                    val segmentIndex = (localFrame - segment.first).toInt()
                                    if (segmentIndex < 0 || segmentIndex * 2 + 1 >= segment.second.size) continue
                                    val l = segment.second[segmentIndex * 2].toDouble()
                                    val r = segment.second[segmentIndex * 2 + 1].toDouble()
                                    val volume = volumeAt(source, time - c.start)
                                    val gain = if ((c.type == "bgm" || c.type == "sfx") && c.bool("duckingEnabled", true) && voiceActive) {
                                        c.number("duckingLevel", 0.25).coerceIn(0.0, 1.0)
                                    } else {
                                        1.0
                                    }
                                    left += l * volume * gain
                                    right += r * volume * gain
                                }
                                input.putShort((left.coerceIn(-1.0, 1.0) * 32767).toInt().toShort())
                                input.putShort((right.coerceIn(-1.0, 1.0) * 32767).toInt().toShort())
                            }
                            codec.queueInputBuffer(inputIndex, 0, count * 4, frame * 1_000_000L / 44_100, 0)
                            frame += count
                        }
                    }
                }
                val index = codec.dequeueOutputBuffer(info, 10_000)
                when {
                    index == MediaCodec.INFO_TRY_AGAIN_LATER -> Unit
                    index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        check(!muxerStarted) { "Audio encoder format changed more than once." }
                        outputTrack = outputMuxer.addTrack(codec.outputFormat)
                        outputMuxer.start()
                        muxerStarted = true
                    }
                    index >= 0 -> {
                        val buffer = codec.getOutputBuffer(index)
                        if (buffer != null && info.size > 0 && (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0) {
                            check(muxerStarted && outputTrack >= 0) { "Audio encoder produced data before its format." }
                            buffer.position(info.offset)
                            buffer.limit(info.offset + info.size)
                            outputMuxer.writeSampleData(outputTrack, buffer, info)
                        }
                        val eos = (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0
                        codec.releaseOutputBuffer(index, false)
                        if (eos) outputDone = true
                    }
                }
            }
            check(muxerStarted) { "The audio encoder did not produce an AAC track." }
            outputMuxer.stop()
        } finally {
            files.values.forEach { try { it.close() } catch (_: Exception) {} }
            try { codec.stop() } catch (_: Exception) {}
            try { codec.release() } catch (_: Exception) {}
            try { muxer?.release() } catch (_: Exception) {}
        }
    }

    private fun parseVolumeKeyframes(clip: Clip): List<VolumeKeyframe> =
        (clip.data["volumeKeyframes"] as? List<*>)?.mapNotNull { raw ->
            val map = raw as? Map<*, *> ?: return@mapNotNull null
            val time = (map["time"] as? Number)?.toDouble() ?: return@mapNotNull null
            val value = (map["value"] as? Number)?.toDouble() ?: return@mapNotNull null
            VolumeKeyframe(time, value, map["easing"] as? String ?: "linear")
        }?.sortedBy { it.time } ?: emptyList()

    private fun drawLetterboxBars(canvas: Canvas, width: Int, height: Int, ratio: Double) {
        val targetRatio = ratio.coerceIn(0.5, 4.0)
        val canvasRatio = width.toDouble() / height
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.BLACK }
        if (targetRatio > canvasRatio) {
            val visibleHeight = width / targetRatio
            val barHeight = ((height - visibleHeight) / 2.0).toFloat()
            canvas.drawRect(0f, 0f, width.toFloat(), barHeight, paint)
            canvas.drawRect(0f, height - barHeight, width.toFloat(), height.toFloat(), paint)
        } else {
            val visibleWidth = height * targetRatio
            val barWidth = ((width - visibleWidth) / 2.0).toFloat()
            canvas.drawRect(0f, 0f, barWidth, height.toFloat(), paint)
            canvas.drawRect(width - barWidth, 0f, width.toFloat(), height.toFloat(), paint)
        }
    }

    private fun volumeAt(source: AudioPcm, elapsed: Double): Double {
        val clip = source.clip
        val base = clip.number("volume", 1.0)
        val points = source.volumeKeyframes
        var keyframeGain = 1.0
        if (points.isNotEmpty()) {
            keyframeGain = when {
                elapsed <= points.first().time -> points.first().value
                elapsed >= points.last().time -> points.last().value
                else -> {
                    var value = points.last().value
                    for (i in 0 until points.lastIndex) {
                        val a = points[i]
                        val b = points[i + 1]
                        if (elapsed in a.time..b.time) {
                            var t = if (b.time == a.time) 1.0 else (elapsed - a.time) / (b.time - a.time)
                            t = when {
                                b.easing.contains("easeInOut", ignoreCase = true) -> if (t < 0.5) 4 * t * t * t else 1 - (-2 * t + 2).let { it * it * it } / 2
                                b.easing.contains("easeIn", ignoreCase = true) -> t * t * t
                                b.easing.contains("easeOut", ignoreCase = true) -> 1 - (1 - t) * (1 - t) * (1 - t)
                                else -> t
                            }
                            value = a.value + (b.value - a.value) * t
                            break
                        }
                    }
                    value
                }
            }
        }
        val crossfade = clip.number("crossfadeSec", 0.0).coerceAtLeast(0.0)
        val fadeIn = maxOf(clip.number("fadeIn", 0.0), crossfade)
        val fadeOut = maxOf(clip.number("fadeOut", 0.0), crossfade)
        val fadeInGain = if (fadeIn > 0.0) (elapsed / fadeIn).coerceIn(0.0, 1.0) else 1.0
        val remaining = clip.duration - elapsed
        val fadeOutGain = if (fadeOut > 0.0) (remaining / fadeOut).coerceIn(0.0, 1.0) else 1.0
        return (base * keyframeGain.coerceAtLeast(0.0) * minOf(fadeInGain, fadeOutGain))
            .coerceAtLeast(0.0)
    }

    private fun mergeTracks(video: File, audio: File?, output: File) {
        val muxer = MediaMuxer(output.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        val extractors = mutableListOf<MediaExtractor>()
        try {
            data class MuxInput(
                val extractor: MediaExtractor,
                val outputTrack: Int,
                var buffer: ByteBuffer,
                var info: MediaCodec.BufferInfo? = null,
            )
            val inputs = listOfNotNull(video, audio).map { file ->
                val extractor = MediaExtractor().also { it.setDataSource(file.absolutePath); extractors.add(it) }
                val track = if (file == video) findTrack(extractor, "video/") else findTrack(extractor, "audio/")
                require(track >= 0) { "Encoded ${if (file == video) "video" else "audio"} track is missing." }
                extractor.selectTrack(track)
                MuxInput(
                    extractor,
                    muxer.addTrack(extractor.getTrackFormat(track)),
                    ByteBuffer.allocateDirect(8 * 1024 * 1024),
                )
            }
            muxer.start()
            fun loadNext(input: MuxInput) {
                val time = input.extractor.sampleTime
                if (time < 0) {
                    input.info = null
                    return
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    val sampleSize = input.extractor.sampleSize
                    if (sampleSize > input.buffer.capacity()) {
                        require(sampleSize <= Int.MAX_VALUE) { "Encoded sample is too large to mux." }
                        input.buffer = ByteBuffer.allocateDirect(sampleSize.toInt())
                    }
                }
                input.buffer.clear()
                val size = input.extractor.readSampleData(input.buffer, 0)
                if (size < 0) {
                    input.info = null
                    return
                }
                val info = MediaCodec.BufferInfo()
                info.set(0, size, time, input.extractor.sampleFlags)
                input.buffer.position(0)
                input.buffer.limit(size)
                input.info = info
            }
            inputs.forEach(::loadNext)
            while (true) {
                val next = inputs.filter { it.info != null }.minByOrNull { it.info!!.presentationTimeUs } ?: break
                muxer.writeSampleData(next.outputTrack, next.buffer, next.info!!)
                next.extractor.advance()
                loadNext(next)
            }
            muxer.stop()
        } finally {
            extractors.forEach { it.release() }
            try { muxer.release() } catch (_: Exception) {}
        }
    }

    private fun findTrack(extractor: MediaExtractor, prefix: String): Int {
        for (index in 0 until extractor.trackCount) {
            if (extractor.getTrackFormat(index).getString(MediaFormat.KEY_MIME)?.startsWith(prefix) == true) return index
        }
        return -1
    }

    private class GlesCompositor(
        private val surface: Surface,
        private val width: Int,
        private val height: Int,
        private val luts: Map<String, CubeLut>,
    ) {
        private data class Target(val texture: Int, val framebuffer: Int)

        private val display: android.opengl.EGLDisplay
        private val eglContext: android.opengl.EGLContext
        private val windowSurface: android.opengl.EGLSurface
        private var videoProgram: Int = 0
        private var bitmapVideoProgram: Int = 0
        private var filterProgram: Int = 0
        private var overlayProgram: Int = 0
        private lateinit var targets: Array<Target>
        private val lutTextures = HashMap<String, Int>()
        private val validatedPrograms = HashSet<Int>()
        private val externalTextures = mutableListOf<Int>()
        private val bitmapTextures = mutableListOf<Int>()
        private var overlayTexture: Int = 0
        private val identityMatrix = floatArrayOf(
            1f, 0f, 0f, 0f,
            0f, 1f, 0f, 0f,
            0f, 0f, 1f, 0f,
            0f, 0f, 0f, 1f,
        )
        private var currentTarget = 0
        private val vertexBuffer = ByteBuffer.allocateDirect(4 * 6 * 4)
            .order(ByteOrder.nativeOrder()).asFloatBuffer()

        init {
            display = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
            check(display != EGL14.EGL_NO_DISPLAY) { "Unable to create EGL display." }
            check(EGL14.eglInitialize(display, IntArray(2), 0, IntArray(2), 0)) { "Unable to initialize EGL." }
            val attributes = intArrayOf(
                EGL14.EGL_RED_SIZE, 8, EGL14.EGL_GREEN_SIZE, 8, EGL14.EGL_BLUE_SIZE, 8,
                EGL14.EGL_ALPHA_SIZE, 8, EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT,
                EGL14.EGL_NONE,
            )
            val configs = arrayOfNulls<android.opengl.EGLConfig>(1)
            val count = IntArray(1)
            check(EGL14.eglChooseConfig(display, attributes, 0, configs, 0, 1, count, 0) && count[0] > 0) {
                "Unable to choose an EGL config."
            }
            val config = configs[0]!!
            eglContext = EGL14.eglCreateContext(
                display,
                config,
                EGL14.EGL_NO_CONTEXT,
                intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE),
                0,
            )
            check(eglContext != EGL14.EGL_NO_CONTEXT) { "Unable to create EGL context." }
            windowSurface = EGL14.eglCreateWindowSurface(display, config, surface, intArrayOf(EGL14.EGL_NONE), 0)
            check(windowSurface != EGL14.EGL_NO_SURFACE) { "Unable to create EGL encoder surface." }
            check(EGL14.eglMakeCurrent(display, windowSurface, windowSurface, eglContext)) {
                "Unable to activate EGL encoder surface."
            }
            GLES20.glDisable(GLES20.GL_DEPTH_TEST)
            GLES20.glDisable(GLES20.GL_CULL_FACE)
            videoProgram = createProgram(VERTEX_SHADER, VIDEO_SHADER)
            bitmapVideoProgram = createProgram(VERTEX_SHADER, BITMAP_VIDEO_SHADER)
            filterProgram = createProgram(VERTEX_SHADER, FILTER_SHADER)
            overlayProgram = createProgram(VERTEX_SHADER, OVERLAY_SHADER)
            targets = Array(2) { createTarget() }
            overlayTexture = createTexture2d()
            GLES20.glViewport(0, 0, width, height)
        }

        fun createExternalTexture(): Int {
            makeCurrent()
            val ids = IntArray(1)
            GLES20.glGenTextures(1, ids, 0)
            GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
            GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, ids[0])
            GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
            GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
            glCheckError("creating the decoder external texture")
            externalTextures += ids[0]
            return ids[0]
        }

        fun createBitmapTexture(): Int {
            makeCurrent()
            val id = createTexture2d()
            glCheckError("creating the fallback bitmap texture")
            bitmapTextures += id
            return id
        }

        fun beginFrame() {
            makeCurrent()
            currentTarget = 0
            GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, targets[currentTarget].framebuffer)
            GLES20.glViewport(0, 0, width, height)
            GLES20.glDisable(GLES20.GL_SCISSOR_TEST)
            GLES20.glDisable(GLES20.GL_BLEND)
            GLES20.glDisable(GLES20.GL_DEPTH_TEST)
            GLES20.glDisable(GLES20.GL_CULL_FACE)
            GLES20.glClearColor(0f, 0f, 0f, 1f)
            GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
            glCheckError("clearing the composition frame")
        }

        fun drawVideo(decoder: GpuVideoDecoder, clip: Clip, time: Double) {
            makeCurrent()
            val layout = normalizeLayout(clip.string("layout", "fullscreen"))
            val rect = when (layout) {
                "pip", "pip-circle" -> RectF(width * 0.52f, height * 0.08f, width * 0.96f, height * 0.45f)
                "split-left" -> RectF(0f, 0f, width / 2f, height.toFloat())
                "split-right" -> RectF(width / 2f, 0f, width.toFloat(), height.toFloat())
                "split-top" -> RectF(0f, 0f, width.toFloat(), height / 2f)
                "split-bottom" -> RectF(0f, height / 2f, width.toFloat(), height.toFloat())
                else -> RectF(0f, 0f, width.toFloat(), height.toFloat())
            }
            val transition = clip.transitionName()
            val transDuration = clip.number("transitionDuration", 0.5).coerceIn(0.0, clip.duration)
            val inProgress = if (transition == "cut" || transDuration <= 0.0) 1.0
                else ((time - clip.start) / transDuration).coerceIn(0.0, 1.0)
            var alpha = clip.number("opacity", 1.0).coerceIn(0.0, 1.0)
            var scale = clip.number("scale", 1.0).coerceIn(0.05, 5.0)
            var dx = clip.number("posX", 0.0).toFloat() * width
            var dy = clip.number("posY", 0.0).toFloat() * height
            var rotation = clip.number("rotation", 0.0).toFloat()
            val fading = transition.contains("fade") || transition.contains("dissolve") ||
                transition.contains("flash") || transition.contains("dip")
            val sliding = transition.contains("slide") || transition.contains("pan") ||
                transition.contains("whip") || transition.contains("swish") ||
                transition.contains("wipe") || transition.contains("shutter")
            val glitching = transition.contains("glitch") || transition.contains("tear") ||
                transition.contains("tracking") || transition.contains("rgb") ||
                transition.contains("static") || transition.contains("signal") ||
                transition.contains("mosh") || transition.contains("chromatic")
            if (fading || transition != "cut" && !sliding && !transition.contains("zoom") &&
                !transition.contains("spin") && !glitching) alpha *= inProgress
            if (sliding) {
                val offset = (1.0 - inProgress) * min(rect.width(), rect.height()) * 0.75
                if (transition.contains("left")) dx -= offset.toFloat()
                else if (transition.contains("up")) dy -= offset.toFloat()
                else if (transition.contains("down")) dy += offset.toFloat()
                else dx += offset.toFloat()
            }
            if (transition.contains("zoom")) scale *= 0.65 + 0.35 * inProgress
            if (transition.contains("spin")) rotation += ((1.0 - inProgress) * Math.PI / 2).toFloat()
            val animation = clip.animationTransform(time)
            alpha *= animation.opacity
            scale = (scale * animation.scale).coerceIn(0.05, 5.0)
            dx += (animation.dx * width).toFloat()
            dy += (animation.dy * height).toFloat()
            rotation += animation.rotation.toFloat()
            val kenBurns = clip.data["kenBurns"] as? Map<*, *>
            if (kenBurns != null) {
                val progress = ((time - clip.start) / clip.duration).coerceIn(0.0, 1.0)
                fun value(key: String, fallback: Double): Double =
                    (kenBurns[key] as? Number)?.toDouble() ?: fallback
                val startScale = value("startScale", 1.0)
                val endScale = value("endScale", 1.1)
                scale = (scale * (startScale + (endScale - startScale) * progress))
                    .coerceIn(0.05, 5.0)
                val startX = value("startX", 0.5)
                val endX = value("endX", 0.5)
                val startY = value("startY", 0.5)
                val endY = value("endY", 0.5)
                dx += ((startX + (endX - startX) * progress - 0.5) * width * 0.4).toFloat()
                dy += ((startY + (endY - startY) * progress - 0.5) * height * 0.4).toFloat()
            }
            val quarterTurn = decoder.rotationDegrees == 90 || decoder.rotationDegrees == 270
            val sourceWidth = if (quarterTurn) decoder.videoHeight else decoder.videoWidth
            val sourceHeight = if (quarterTurn) decoder.videoWidth else decoder.videoHeight
            val sourceRatio = sourceWidth.toFloat() / sourceHeight
            val destinationRatio = rect.width() / rect.height()
            val videoTexCoords = if (sourceRatio > destinationRatio) {
                val crop = (destinationRatio / sourceRatio).coerceIn(0f, 1f)
                val start = (1f - crop) / 2f
                floatArrayOf(start, 1f, start, 0f, 1f - start, 1f, 1f - start, 0f)
            } else {
                val crop = (sourceRatio / destinationRatio).coerceIn(0f, 1f)
                val start = (1f - crop) / 2f
                floatArrayOf(0f, 1f - start, 0f, start, 1f, 1f - start, 1f, start)
            }
            if (!decoder.usingBitmapFallback && decoder.rotationDegrees != 0) {
                for (index in 0 until videoTexCoords.size step 2) {
                    val u = videoTexCoords[index]
                    val v = videoTexCoords[index + 1]
                    when (decoder.rotationDegrees) {
                        90 -> {
                            videoTexCoords[index] = 1f - v
                            videoTexCoords[index + 1] = u
                        }
                        180 -> {
                            videoTexCoords[index] = 1f - u
                            videoTexCoords[index + 1] = 1f - v
                        }
                        270 -> {
                            videoTexCoords[index] = v
                            videoTexCoords[index + 1] = 1f - u
                        }
                    }
                }
            }
            if (decoder.usingBitmapFallback) {
                for (index in 1 until videoTexCoords.size step 2) {
                    videoTexCoords[index] = 1f - videoTexCoords[index]
                }
            }
            val corners = transformedCorners(rect, rect.centerX() + dx, rect.centerY() + dy, scale.toFloat(), rotation)
            GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, targets[currentTarget].framebuffer)
            GLES20.glViewport(0, 0, width, height)
            if (layout != "fullscreen") {
                GLES20.glEnable(GLES20.GL_SCISSOR_TEST)
                GLES20.glScissor(
                    rect.left.toInt().coerceIn(0, width),
                    (height - rect.bottom.toInt()).coerceIn(0, height),
                    rect.width().toInt().coerceAtLeast(1),
                    rect.height().toInt().coerceAtLeast(1),
                )
            }
            GLES20.glEnable(GLES20.GL_BLEND)
            GLES20.glBlendFunc(GLES20.GL_SRC_ALPHA, GLES20.GL_ONE_MINUS_SRC_ALPHA)
            val program = if (decoder.usingBitmapFallback) bitmapVideoProgram else videoProgram
            GLES20.glUseProgram(program)
            glCheckError("selecting the video frame program")
            val textureMatrixLocation = requiredUniform(program, "uTextureMatrix")
            GLES20.glUniformMatrix4fv(textureMatrixLocation, 1, false, decoder.textureMatrix, 0)
            glCheckError("setting the video texture matrix")
            GLES20.glUniform1f(requiredUniform(program, "uAlpha"), alpha.toFloat().coerceIn(0f, 1f))
            optionalUniform(program, "uCircle")?.let {
                GLES20.glUniform1f(it, if (layout == "pip-circle") 1f else 0f)
            }
            if (decoder.usingBitmapFallback) {
                GLES20.glActiveTexture(GLES20.GL_TEXTURE1)
                GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, decoder.bitmapTextureId)
                glCheckError("binding the fallback video texture")
                val bitmap = decoder.takeBitmapFrame()
                if (bitmap != null) {
                    try {
                        GLUtils.texImage2D(GLES20.GL_TEXTURE_2D, 0, bitmap, 0)
                        decoder.markBitmapTextureUploaded()
                        glCheckError("uploading the fallback video frame")
                    } finally {
                        bitmap.recycle()
                    }
                } else if (!decoder.bitmapTextureUploaded) {
                    error("The fallback video decoder did not provide a bitmap frame.")
                }
            } else {
                GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
                GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, decoder.textureId)
                glCheckError("binding the external video texture")
            }
            GLES20.glUniform1i(requiredUniform(program, "uTexture"), if (decoder.usingBitmapFallback) 1 else 0)
            setGradeUniforms(program, clip)
            val lutPath = clip.string("lutPath")
            bindLut(program, lutPath)
            drawGeometry(program, corners, videoTexCoords)
            GLES20.glDisable(GLES20.GL_SCISSOR_TEST)
            GLES20.glDisable(GLES20.GL_BLEND)
            glCheckError("drawing a video frame")
        }

        fun applyAdjustment(clip: Clip) {
            makeCurrent()
            val opacity = clip.number("opacity", 1.0).toFloat().coerceIn(0f, 1f)
            if (opacity <= 0f) return
            val nextTarget = 1 - currentTarget
            GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, targets[nextTarget].framebuffer)
            GLES20.glViewport(0, 0, width, height)
            GLES20.glDisable(GLES20.GL_BLEND)
            GLES20.glUseProgram(filterProgram)
            glCheckError("selecting the video adjustment program")
            GLES20.glUniformMatrix4fv(
                requiredUniform(filterProgram, "uTextureMatrix"),
                1,
                false,
                identityMatrix,
                0,
            )
            glCheckError("setting the adjustment texture matrix")
            GLES20.glActiveTexture(GLES20.GL_TEXTURE1)
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, targets[currentTarget].texture)
            glCheckError("binding the adjustment source texture")
            GLES20.glUniform1i(requiredUniform(filterProgram, "uTexture"), 1)
            GLES20.glUniform1f(requiredUniform(filterProgram, "uEffectAlpha"), opacity)
            GLES20.glUniform1f(requiredUniform(filterProgram, "uAlpha"), 1f)
            setGradeUniforms(filterProgram, clip)
            bindLut(filterProgram, clip.string("lutPath"))
            drawGeometry(filterProgram, fullscreenCorners(), TEX_FLIPPED)
            currentTarget = nextTarget
            glCheckError("applying a video adjustment")
        }

        fun drawOverlay(bitmap: Bitmap) {
            makeCurrent()
            GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, targets[currentTarget].framebuffer)
            GLES20.glViewport(0, 0, width, height)
            GLES20.glEnable(GLES20.GL_BLEND)
            GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA)
            GLES20.glUseProgram(overlayProgram)
            glCheckError("selecting the video overlay program")
            GLES20.glUniformMatrix4fv(
                requiredUniform(overlayProgram, "uTextureMatrix"),
                1,
                false,
                identityMatrix,
                0,
            )
            glCheckError("setting the overlay texture matrix")
            GLES20.glActiveTexture(GLES20.GL_TEXTURE1)
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, overlayTexture)
            glCheckError("binding the overlay texture")
            GLUtils.texImage2D(GLES20.GL_TEXTURE_2D, 0, bitmap, 0)
            GLES20.glUniform1i(requiredUniform(overlayProgram, "uTexture"), 1)
            drawGeometry(overlayProgram, fullscreenCorners(), TEX_NORMAL)
            GLES20.glDisable(GLES20.GL_BLEND)
            glCheckError("drawing the video overlay")
        }

        fun finish(presentationTimeUs: Long) {
            makeCurrent()
            GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, 0)
            GLES20.glViewport(0, 0, width, height)
            GLES20.glDisable(GLES20.GL_BLEND)
            GLES20.glClearColor(0f, 0f, 0f, 1f)
            GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
            GLES20.glUseProgram(overlayProgram)
            glCheckError("selecting the encoded-frame program")
            GLES20.glUniformMatrix4fv(
                requiredUniform(overlayProgram, "uTextureMatrix"),
                1,
                false,
                identityMatrix,
                0,
            )
            glCheckError("setting the encoded-frame texture matrix")
            GLES20.glActiveTexture(GLES20.GL_TEXTURE1)
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, targets[currentTarget].texture)
            glCheckError("binding the encoded-frame texture")
            GLES20.glUniform1i(requiredUniform(overlayProgram, "uTexture"), 1)
            drawGeometry(overlayProgram, fullscreenCorners(), TEX_FLIPPED)
            glCheckError("drawing the encoded frame")
            check(EGLExt.eglPresentationTimeANDROID(display, windowSurface, presentationTimeUs * 1000L)) {
                "Unable to set EGL presentation timestamp."
            }
            check(EGL14.eglSwapBuffers(display, windowSurface)) { "Unable to write encoded video frame." }
        }

        fun release() {
            val framebufferIds = IntArray(targets.size) { targets[it].framebuffer }
            val targetTextures = IntArray(targets.size) { targets[it].texture }
            GLES20.glDeleteFramebuffers(framebufferIds.size, framebufferIds, 0)
            GLES20.glDeleteTextures(targetTextures.size, targetTextures, 0)
            GLES20.glDeleteTextures(1, intArrayOf(overlayTexture), 0)
            if (externalTextures.isNotEmpty()) {
                val ids = externalTextures.toIntArray()
                GLES20.glDeleteTextures(ids.size, ids, 0)
            }
            if (lutTextures.isNotEmpty()) {
                val ids = lutTextures.values.toIntArray()
                GLES20.glDeleteTextures(ids.size, ids, 0)
            }
            GLES20.glDeleteProgram(videoProgram)
            GLES20.glDeleteProgram(bitmapVideoProgram)
            GLES20.glDeleteProgram(filterProgram)
            GLES20.glDeleteProgram(overlayProgram)
            if (bitmapTextures.isNotEmpty()) {
                val ids = bitmapTextures.toIntArray()
                GLES20.glDeleteTextures(ids.size, ids, 0)
            }
            EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
            EGL14.eglDestroySurface(display, windowSurface)
            EGL14.eglDestroyContext(display, eglContext)
            EGL14.eglTerminate(display)
            surface.release()
        }

        private fun setGradeUniforms(program: Int, clip: Clip) {
            val lutPath = clip.string("lutPath").lowercase()
            val hasBuiltinGrade = lutPath == "builtin://teal_orange.cube" ||
                lutPath == "builtin://kodak_2383.cube"
            var brightness = clip.number("brightness", 0.0).coerceIn(-1.0, 1.0)
            var contrast = clip.number("contrast", 1.0).coerceIn(0.0, 3.0) *
                if (hasBuiltinGrade) 1.05 else 1.0
            val saturation = clip.number("saturation", 1.0).coerceIn(0.0, 3.0) *
                if (hasBuiltinGrade) 1.05 else 1.0
            if (lutPath == "builtin://glow.fs") {
                contrast *= 0.94
                brightness = (brightness + 0.03).coerceIn(-1.0, 1.0)
            }
            val (redBias, greenBias, blueBias) = when (lutPath) {
                "builtin://teal_orange.cube" -> Triple(5f / 255f, 2f / 255f, -5f / 255f)
                "builtin://kodak_2383.cube" -> Triple(7f / 255f, 2f / 255f, -5f / 255f)
                "builtin://glow.fs" -> Triple(0f, 0f, 0f)
                else -> Triple(0f, 0f, 0f)
            }
            GLES20.glUniform1f(
                requiredUniform(program, "uBrightness"),
                brightness.toFloat(),
            )
            GLES20.glUniform1f(requiredUniform(program, "uContrast"), contrast.toFloat())
            GLES20.glUniform1f(requiredUniform(program, "uSaturation"), saturation.toFloat())
            GLES20.glUniform1f(
                requiredUniform(program, "uWarmth"),
                clip.number("warmth", 0.0).coerceIn(-1.0, 1.0).toFloat(),
            )
            GLES20.glUniform1f(
                requiredUniform(program, "uVignette"),
                clip.number("vignette", 0.0).coerceIn(0.0, 1.0).toFloat(),
            )
            GLES20.glUniform3f(
                requiredUniform(program, "uGradeBias"),
                redBias,
                greenBias,
                blueBias,
            )
        }

        private fun bindLut(program: Int, path: String) {
            val lut = luts[path]
            optionalUniform(program, "uLut")?.let {
                GLES20.glUniform1i(it, if (lut == null) 1 else 2)
            }
            optionalUniform(program, "uHasLut")?.let {
                GLES20.glUniform1i(it, if (lut == null) 0 else 1)
            }
            glCheckError("setting LUT sampler uniforms")
            if (lut == null) {
                return
            }
            val textureId = lutTextures.getOrPut(path) {
                val maxSize = IntArray(1)
                GLES20.glGetIntegerv(GLES20.GL_MAX_TEXTURE_SIZE, maxSize, 0)
                require(lut.size * lut.size <= maxSize[0]) { "The .cube LUT exceeds this device's GL texture limit: $path" }
                val ids = IntArray(1)
                GLES20.glGenTextures(1, ids, 0)
                GLES20.glActiveTexture(GLES20.GL_TEXTURE0 + 2)
                GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, ids[0])
                glCheckError("binding the LUT texture")
                GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
                GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
                GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
                GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
                val bitmap = lut.toBitmap()
                try {
                    GLUtils.texImage2D(GLES20.GL_TEXTURE_2D, 0, bitmap, 0)
                    glCheckError("uploading the LUT texture")
                } finally {
                    bitmap.recycle()
                }
                ids[0]
            }
            // The source is sampled on unit 1 at the same time, so the LUT needs its own 2D unit.
            GLES20.glActiveTexture(GLES20.GL_TEXTURE0 + 2)
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, textureId)
            glCheckError("binding the LUT texture")
            optionalUniform(program, "uLutSize")?.let { GLES20.glUniform1f(it, lut.size.toFloat()) }
            optionalUniform(program, "uDomainMin")?.let { GLES20.glUniform3fv(it, 1, lut.domainMin, 0) }
            optionalUniform(program, "uDomainMax")?.let { GLES20.glUniform3fv(it, 1, lut.domainMax, 0) }
            GLES20.glActiveTexture(GLES20.GL_TEXTURE1)
        }

        private fun createTarget(): Target {
            val textureIds = IntArray(1)
            GLES20.glGenTextures(1, textureIds, 0)
            GLES20.glActiveTexture(GLES20.GL_TEXTURE1)
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, textureIds[0])
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
            GLES20.glTexImage2D(GLES20.GL_TEXTURE_2D, 0, GLES20.GL_RGBA, width, height, 0, GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, null)
            val framebufferIds = IntArray(1)
            GLES20.glGenFramebuffers(1, framebufferIds, 0)
            GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, framebufferIds[0])
            GLES20.glFramebufferTexture2D(GLES20.GL_FRAMEBUFFER, GLES20.GL_COLOR_ATTACHMENT0, GLES20.GL_TEXTURE_2D, textureIds[0], 0)
            check(GLES20.glCheckFramebufferStatus(GLES20.GL_FRAMEBUFFER) == GLES20.GL_FRAMEBUFFER_COMPLETE) {
                "Unable to create an OpenGL composition target."
            }
            return Target(textureIds[0], framebufferIds[0])
        }

        private fun createTexture2d(): Int {
            val ids = IntArray(1)
            GLES20.glGenTextures(1, ids, 0)
            GLES20.glActiveTexture(GLES20.GL_TEXTURE1)
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, ids[0])
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
            return ids[0]
        }

        private fun makeCurrent() {
            check(EGL14.eglMakeCurrent(display, windowSurface, windowSurface, eglContext)) {
                "Unable to activate the EGL encoder surface."
            }
        }

        private fun glCheckError(operation: String) {
            val error = GLES20.glGetError()
            check(error == GLES20.GL_NO_ERROR) {
                "OpenGL error 0x${Integer.toHexString(error)} while $operation."
            }
        }

        private fun optionalUniform(program: Int, name: String): Int? {
            return GLES20.glGetUniformLocation(program, name).takeIf { it >= 0 }
        }

        private fun drawGeometry(program: Int, corners: FloatArray, texCoords: FloatArray) {
            GLES20.glUseProgram(program)
            glCheckError("selecting the geometry shader program")
            val localCoords = floatArrayOf(0f, 0f, 0f, 1f, 1f, 0f, 1f, 1f)
            vertexBuffer.clear()
            for (vertex in 0..3) {
                vertexBuffer.put(corners[vertex * 2])
                vertexBuffer.put(corners[vertex * 2 + 1])
                vertexBuffer.put(texCoords[vertex * 2])
                vertexBuffer.put(texCoords[vertex * 2 + 1])
                vertexBuffer.put(localCoords[vertex * 2])
                vertexBuffer.put(localCoords[vertex * 2 + 1])
            }
            vertexBuffer.position(0)
            GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
            glCheckError("unbinding the geometry vertex buffer")
            val maxAttribs = IntArray(1)
            GLES20.glGetIntegerv(GLES20.GL_MAX_VERTEX_ATTRIBS, maxAttribs, 0)
            for (index in 0 until maxAttribs[0]) {
                GLES20.glDisableVertexAttribArray(index)
            }
            val position = GLES20.glGetAttribLocation(program, "aPosition")
            val texCoord = GLES20.glGetAttribLocation(program, "aTexCoord")
            val local = GLES20.glGetAttribLocation(program, "aLocal")
            if (position >= 0) {
                GLES20.glEnableVertexAttribArray(position)
                GLES20.glVertexAttribPointer(position, 2, GLES20.GL_FLOAT, false, 24, vertexBuffer)
                glCheckError("setting the position vertex attribute")
            }
            if (texCoord >= 0) {
                vertexBuffer.position(2)
                GLES20.glEnableVertexAttribArray(texCoord)
                GLES20.glVertexAttribPointer(texCoord, 2, GLES20.GL_FLOAT, false, 24, vertexBuffer)
                glCheckError("setting the texture-coordinate vertex attribute")
            }
            if (local >= 0) {
                vertexBuffer.position(4)
                GLES20.glEnableVertexAttribArray(local)
                GLES20.glVertexAttribPointer(local, 2, GLES20.GL_FLOAT, false, 24, vertexBuffer)
                glCheckError("setting the local-coordinate vertex attribute")
            }
            if (validatedPrograms.add(program)) {
                GLES20.glValidateProgram(program)
                glCheckError("validating the geometry shader program")
                val status = IntArray(1)
                GLES20.glGetProgramiv(program, GLES20.GL_VALIDATE_STATUS, status, 0)
                check(status[0] == GLES20.GL_TRUE) {
                    "Unable to validate OpenGL geometry program $program: ${GLES20.glGetProgramInfoLog(program)}"
                }
            }
            GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
            glCheckError("drawing geometry")
        }

        private fun fullscreenCorners() = floatArrayOf(-1f, 1f, -1f, -1f, 1f, 1f, 1f, -1f)

        private fun transformedCorners(rect: RectF, centerX: Float, centerY: Float, scale: Float, rotation: Float): FloatArray {
            val c = kotlin.math.cos(rotation.toDouble()).toFloat()
            val s = kotlin.math.sin(rotation.toDouble()).toFloat()
            val points = arrayOf(
                floatArrayOf(rect.left, rect.top),
                floatArrayOf(rect.left, rect.bottom),
                floatArrayOf(rect.right, rect.top),
                floatArrayOf(rect.right, rect.bottom),
            )
            val out = FloatArray(8)
            for (i in points.indices) {
                val localX = (points[i][0] - rect.centerX()) * scale
                val localY = (points[i][1] - rect.centerY()) * scale
                val x = centerX + localX * c - localY * s
                val y = centerY + localX * s + localY * c
                out[i * 2] = x / width * 2f - 1f
                out[i * 2 + 1] = 1f - y / height * 2f
            }
            return out
        }

        private fun createProgram(vertexSource: String, fragmentSource: String): Int {
            val vertex = compileShader(GLES20.GL_VERTEX_SHADER, vertexSource)
            var fragment = 0
            var program = 0
            try {
                fragment = compileShader(GLES20.GL_FRAGMENT_SHADER, fragmentSource)
                program = GLES20.glCreateProgram()
                check(program != 0) { "Unable to create an OpenGL shader program." }
                GLES20.glAttachShader(program, vertex)
                GLES20.glAttachShader(program, fragment)
                GLES20.glLinkProgram(program)
                val status = IntArray(1)
                GLES20.glGetProgramiv(program, GLES20.GL_LINK_STATUS, status, 0)
                if (status[0] != GLES20.GL_TRUE) {
                    throw RuntimeException(
                        "Unable to link an OpenGL compositor shader: ${GLES20.glGetProgramInfoLog(program)}",
                    )
                }
                glCheckError("linking an OpenGL compositor shader")
                return program
            } catch (error: Exception) {
                if (program != 0) GLES20.glDeleteProgram(program)
                throw error
            } finally {
                GLES20.glDeleteShader(vertex)
                if (fragment != 0) GLES20.glDeleteShader(fragment)
            }
        }

        private fun compileShader(type: Int, source: String): Int {
            val shader = GLES20.glCreateShader(type)
            if (shader == 0) throw RuntimeException("Unable to create an OpenGL shader (type $type).")
            GLES20.glShaderSource(shader, source)
            GLES20.glCompileShader(shader)
            val status = IntArray(1)
            GLES20.glGetShaderiv(shader, GLES20.GL_COMPILE_STATUS, status, 0)
            if (status[0] != GLES20.GL_TRUE) {
                val infoLog = GLES20.glGetShaderInfoLog(shader)
                GLES20.glDeleteShader(shader)
                throw RuntimeException("Unable to compile an OpenGL compositor shader: $infoLog")
            }
            glCheckError("compiling an OpenGL compositor shader")
            return shader
        }

        private fun requiredUniform(program: Int, name: String): Int {
            val location = GLES20.glGetUniformLocation(program, name)
            check(location >= 0) { "Required OpenGL uniform '$name' is unavailable in program $program." }
            return location
        }

        companion object {
            private val TEX_NORMAL = floatArrayOf(0f, 0f, 0f, 1f, 1f, 0f, 1f, 1f)
            private val TEX_FLIPPED = floatArrayOf(0f, 1f, 0f, 0f, 1f, 1f, 1f, 0f)
            private const val VERTEX_SHADER = """
                attribute vec2 aPosition;
                attribute vec2 aTexCoord;
                attribute vec2 aLocal;
                uniform mat4 uTextureMatrix;
                varying vec2 vTexCoord;
                varying vec2 vLocal;
                void main() {
                    gl_Position = vec4(aPosition, 0.0, 1.0);
                    vTexCoord = (uTextureMatrix * vec4(aTexCoord, 0.0, 1.0)).xy;
                    vLocal = aLocal;
                }
            """
            private const val GRADE_FUNCTION = """
                uniform float uBrightness;
                uniform float uContrast;
                uniform float uSaturation;
                uniform float uWarmth;
                uniform float uVignette;
                uniform float uEffectAlpha;
                uniform vec3 uGradeBias;
                uniform float uLutSize;
                uniform int uHasLut;
                uniform vec3 uDomainMin;
                uniform vec3 uDomainMax;
                uniform sampler2D uLut;
                vec3 grade(vec3 source, vec2 uv) {
                    vec3 c = (source - vec3(0.5)) * uContrast + vec3(0.5 + uBrightness);
                    float luma = dot(c, vec3(0.213, 0.715, 0.072));
                    c = mix(vec3(luma), c, uSaturation);
                    c += uGradeBias;
                    c += vec3(uWarmth * 0.08, 0.0, -uWarmth * 0.08);
                    if (uHasLut == 1) {
                        vec3 p = clamp((c - uDomainMin) / (uDomainMax - uDomainMin), 0.0, 1.0);
                        float blue = p.b * (uLutSize - 1.0);
                        float b0 = floor(blue);
                        float b1 = min(uLutSize - 1.0, b0 + 1.0);
                        float x0 = (b0 * uLutSize + p.r * (uLutSize - 1.0) + 0.5) / (uLutSize * uLutSize);
                        float x1 = (b1 * uLutSize + p.r * (uLutSize - 1.0) + 0.5) / (uLutSize * uLutSize);
                        float y = (p.g * (uLutSize - 1.0) + 0.5) / uLutSize;
                        c = mix(texture2D(uLut, vec2(x0, y)).rgb,
                                texture2D(uLut, vec2(x1, y)).rgb, fract(blue));
                    }
                    float edge = clamp((distance(uv, vec2(0.5)) - 0.35) / 0.35710678, 0.0, 1.0);
                    c *= 1.0 - uVignette * 0.75 * edge * edge;
                    return c;
                }
            """
            private val VIDEO_SHADER = """#extension GL_OES_EGL_image_external : require
                precision highp float;
                varying vec2 vTexCoord;
                varying vec2 vLocal;
                uniform samplerExternalOES uTexture;
                uniform float uAlpha;
                uniform float uCircle;
                $GRADE_FUNCTION
                void main() {
                    if (uCircle > 0.5 && distance(vLocal, vec2(0.5)) > 0.5) discard;
                    vec4 src = texture2D(uTexture, vTexCoord);
                    gl_FragColor = vec4(grade(src.rgb, vLocal), src.a * uAlpha);
                }
            """
            private val BITMAP_VIDEO_SHADER = """
                precision highp float;
                varying vec2 vTexCoord;
                varying vec2 vLocal;
                uniform sampler2D uTexture;
                uniform float uAlpha;
                uniform float uCircle;
                $GRADE_FUNCTION
                void main() {
                    if (uCircle > 0.5 && distance(vLocal, vec2(0.5)) > 0.5) discard;
                    vec4 src = texture2D(uTexture, vTexCoord);
                    gl_FragColor = vec4(grade(src.rgb, vLocal), src.a * uAlpha);
                }
            """
            private val FILTER_SHADER = """
                precision highp float;
                varying vec2 vTexCoord;
                varying vec2 vLocal;
                uniform sampler2D uTexture;
                uniform float uAlpha;
                $GRADE_FUNCTION
                void main() {
                    vec4 src = texture2D(uTexture, vTexCoord);
                    gl_FragColor = vec4(mix(src.rgb, grade(src.rgb, vLocal), uEffectAlpha), src.a * uAlpha);
                }
            """
            private const val OVERLAY_SHADER = """
                precision mediump float;
                varying vec2 vTexCoord;
                uniform sampler2D uTexture;
                void main() { gl_FragColor = texture2D(uTexture, vTexCoord); }
            """
        }
    }

    private fun publish(tempFile: File, requestedPath: String?): String {
        val requestedName = requestedPath?.substringAfterLast('/')?.substringAfterLast('\\')
        val fileName = (requestedName ?: "ExecuterPro_${System.currentTimeMillis()}.mp4")
            .replace(Regex("[^A-Za-z0-9._-]"), "_")
            .let { if (it.endsWith(".mp4", ignoreCase = true)) it else "$it.mp4" }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Video.Media.DISPLAY_NAME, fileName)
                put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
                put(MediaStore.Video.Media.RELATIVE_PATH, "${Environment.DIRECTORY_MOVIES}/ExecuterPro")
                put(MediaStore.Video.Media.IS_PENDING, 1)
            }
            val uri = context.contentResolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, values)
                ?: error("Unable to create the Gallery video entry.")
            try {
                val output = context.contentResolver.openOutputStream(uri, "w")
                    ?: error("Unable to open the Gallery video output.")
                output.use { FileInputStream(tempFile).use { input -> input.copyTo(it) } }
                context.contentResolver.update(uri, ContentValues().apply {
                    put(MediaStore.Video.Media.IS_PENDING, 0)
                }, null, null)
            } catch (error: Exception) {
                context.contentResolver.delete(uri, null, null)
                throw error
            }
            return "${Environment.DIRECTORY_MOVIES}/ExecuterPro/$fileName"
        }
        val directory = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_MOVIES), "ExecuterPro")
        require(directory.exists() || directory.mkdirs()) { "Unable to create the Movies/ExecuterPro folder." }
        val destination = File(directory, fileName)
        FileInputStream(tempFile).use { input -> FileOutputStream(destination).use { input.copyTo(it) } }
        MediaScannerConnection.scanFile(context, arrayOf(destination.absolutePath), arrayOf("video/mp4"), null)
        return destination.absolutePath
    }
}
