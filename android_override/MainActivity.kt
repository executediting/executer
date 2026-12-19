package com.executor.studio

import android.graphics.Bitmap
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.media.MediaMetadataRetriever
import android.media.MediaPlayer
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import androidx.core.content.FileProvider
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteOrder
import java.net.HttpURLConnection
import java.net.URL
import kotlin.concurrent.thread
import kotlin.math.PI
import kotlin.math.exp
import kotlin.math.sin
import kotlin.math.abs
import kotlin.random.Random

class MainActivity : FlutterActivity() {
    private val channelName = "executer_pro/media"
    private val exportProgressChannelName = "executer_pro/export_progress"
    private var mediaPlayer: MediaPlayer? = null
    private val audioWaveformCache = object : LinkedHashMap<String, List<Double>>(16, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, List<Double>>?) =
            size > 64
    }
    @Volatile private var stopSynth = false
    @Volatile private var exportProgressSink: EventChannel.EventSink? = null
    @Volatile private var exportInProgress = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, exportProgressChannelName)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    exportProgressSink = events
                }

                override fun onCancel(arguments: Any?) {
                    exportProgressSink = null
                }
            })
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getAppVersionCode" -> {
                        val packageInfo = packageManager.getPackageInfo(packageName, 0)
                        @Suppress("DEPRECATION")
                        val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                            packageInfo.longVersionCode
                        } else {
                            packageInfo.versionCode.toLong()
                        }
                        result.success(versionCode)
                    }
                    "getMediaDurationSec" -> {
                        val path = call.argument<String>("path") ?: ""
                        thread(name = "executer-media-duration") {
                            try {
                                val durationSec = getMediaDurationSec(path)
                                runOnUiThread { result.success(durationSec) }
                            } catch (error: Exception) {
                                runOnUiThread {
                                    result.error(
                                        "MEDIA_DURATION_FAILED",
                                        error.message ?: "Could not read the media duration.",
                                        null,
                                    )
                                }
                            }
                        }
                    }
                    "copyMediaToCache" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrBlank()) {
                            result.error("INVALID_MEDIA_PATH", "A media URI is required.", null)
                        } else {
                            thread(name = "executer-media-copy") {
                                try {
                                    val copiedPath = copyMediaToCache(path)
                                    runOnUiThread { result.success(copiedPath) }
                                } catch (error: Exception) {
                                    runOnUiThread {
                                        result.error(
                                            "MEDIA_COPY_FAILED",
                                            error.message ?: "Could not copy selected media.",
                                            null,
                                        )
                                    }
                                }
                            }
                        }
                    }
                    "downloadAndInstallApk" -> {
                        val apkUrl = call.argument<String>("url")
                        if (apkUrl.isNullOrBlank()) {
                            result.error("INVALID_URL", "An APK download URL is required.", null)
                        } else {
                            downloadAndInstallApk(apkUrl, result)
                        }
                    }
                    "extractThumbnails" -> {
                        val videoPath = call.argument<String>("videoPath") ?: ""
                        val outDir = call.argument<String>("outDir") ?: cacheDir.absolutePath
                        val count = (call.argument<Int>("count") ?: 8).coerceIn(2, 24)
                        thread(name = "executer-thumbnail-extract") {
                            try {
                                val paths = extractFrames(videoPath, outDir, count)
                                runOnUiThread { result.success(paths) }
                            } catch (error: Exception) {
                                runOnUiThread {
                                    result.error(
                                        "THUMBNAIL_EXTRACTION_FAILED",
                                        error.message ?: "Could not extract video thumbnails.",
                                        null,
                                    )
                                }
                            }
                        }
                    }
                    "extractAudioWaveform" -> {
                        val path = call.argument<String>("path") ?: ""
                        val samples = call.argument<Int>("samples") ?: 256
                        thread(name = "executer-audio-waveform") {
                            try {
                                val waveform = extractAudioWaveform(path, samples)
                                runOnUiThread { result.success(waveform) }
                            } catch (error: Exception) {
                                runOnUiThread {
                                    result.error(
                                        "AUDIO_WAVEFORM_FAILED",
                                        error.message ?: "Audio waveform extraction failed.",
                                        null,
                                    )
                                }
                            }
                        }
                    }
                    "previewAudio" -> {
                        val id = call.argument<String>("id") ?: ""
                        val isSfx = call.argument<Boolean>("isSfx") ?: false
                        val category = call.argument<String>("category") ?: ""
                        val filePath = call.argument<String>("filePath") ?: ""
                        playPreview(id, isSfx, category, filePath)
                        result.success(true)
                    }
                    "stopAudio" -> {
                        stopAllAudio()
                        result.success(true)
                    }
                    "exportProject" -> {
                        @Suppress("UNCHECKED_CAST")
                        val config = call.arguments as? Map<String, Any?>
                        if (config == null) {
                            result.error("INVALID_EXPORT", "An export configuration is required.", null)
                        } else if (exportInProgress) {
                            result.error("EXPORT_BUSY", "An export is already in progress.", null)
                        } else {
                            exportInProgress = true
                            thread(name = "executer-video-export") {
                                try {
                                    val path = VideoExporter(this) { progress ->
                                        runOnUiThread { exportProgressSink?.success(progress) }
                                    }.export(config)
                                    runOnUiThread {
                                        exportInProgress = false
                                        result.success(path)
                                    }
                                } catch (error: Exception) {
                                    runOnUiThread {
                                        exportInProgress = false
                                        result.error(
                                            "EXPORT_FAILED",
                                            error.message ?: "The MP4 export failed.",
                                            null,
                                        )
                                    }
                                }
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun copyMediaToCache(path: String): String {
        val sourceUri = Uri.parse(path)
        val displayName = if (sourceUri.scheme == "content") {
            contentResolver.query(sourceUri, null, null, null, null)?.use { cursor ->
                val nameIndex = cursor.getColumnIndex(android.provider.OpenableColumns.DISPLAY_NAME)
                if (nameIndex >= 0 && cursor.moveToFirst()) cursor.getString(nameIndex) else null
            }
        } else {
            sourceUri.lastPathSegment
        }
        val extension = displayName
            ?.substringAfterLast('.', "")
            ?.takeIf { it.isNotBlank() }
            ?: contentResolver.getType(sourceUri)?.let {
                android.webkit.MimeTypeMap.getSingleton().getExtensionFromMimeType(it)
            }
            ?: "media"
        val safeName = (displayName ?: "media.$extension")
            .map { character ->
                if (character.isLetterOrDigit() || character == '.' || character == '_' || character == '-') {
                    character
                } else {
                    '_'
                }
            }
            .joinToString("")
        val directory = File(cacheDir, "media_imports")
        if (!directory.exists() && !directory.mkdirs()) {
            throw IllegalStateException("Could not create the media cache directory.")
        }
        val destination = File(
            directory,
            "${System.currentTimeMillis()}_${safeName.ifBlank { "media.$extension" }}",
        )
        val input = if (sourceUri.scheme == "content") {
            contentResolver.openInputStream(sourceUri)
        } else {
            val sourceFile = if (sourceUri.scheme == "file") {
                File(sourceUri.path ?: throw IllegalArgumentException("Invalid media file URI."))
            } else {
                File(path)
            }
            if (!sourceFile.isFile) {
                throw IllegalArgumentException("The selected media file is unavailable.")
            }
            sourceFile.inputStream()
        } ?: throw IllegalArgumentException("Android could not open the selected media.")
        input.use { source ->
            FileOutputStream(destination).use { output -> source.copyTo(output) }
        }
        if (!destination.isFile || destination.length() == 0L) {
            destination.delete()
            throw IllegalStateException("The selected media copy is empty.")
        }
        return destination.absolutePath
    }

    private fun getMediaDurationSec(path: String): Double {
        require(path.isNotBlank()) { "A media file path is required." }
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(path)
            val durMs = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull()
                ?: throw IllegalStateException("Android could not detect the media duration.")
            require(durMs > 0L) { "Android could not detect a valid media duration." }
            durMs.coerceAtLeast(0L) / 1000.0
        } finally {
            retriever.release()
        }
    }

    private fun extractAudioWaveform(path: String, samples: Int): List<Double> {
        require(path.isNotBlank()) { "A media file path is required." }
        require(samples in 1..8192) { "Waveform samples must be between 1 and 8192." }
        val sourceFile = File(path)
        val cacheKey = "$path:${sourceFile.length()}:${sourceFile.lastModified()}:$samples"
        synchronized(audioWaveformCache) {
            audioWaveformCache[cacheKey]?.let { return it }
        }

        val extractor = MediaExtractor()
        var descriptor: android.os.ParcelFileDescriptor? = null
        var decoder: MediaCodec? = null
        try {
            val uri = Uri.parse(path)
            descriptor = when (uri.scheme) {
                "content" -> {
                    val opened = contentResolver.openFileDescriptor(uri, "r")
                        ?: error("Unable to open audio media URI: $path")
                    extractor.setDataSource(opened.fileDescriptor)
                    opened
                }
                "file" -> {
                    extractor.setDataSource(uri.path ?: path)
                    null
                }
                else -> {
                    extractor.setDataSource(path)
                    null
                }
            }

            var audioTrack = -1
            var format: MediaFormat? = null
            for (index in 0 until extractor.trackCount) {
                val candidate = extractor.getTrackFormat(index)
                if (candidate.getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true) {
                    audioTrack = index
                    format = candidate
                    break
                }
            }
            if (audioTrack < 0 || format == null) {
                val silent = List(samples) { 0.0 }
                synchronized(audioWaveformCache) { audioWaveformCache[cacheKey] = silent }
                return silent
            }

            val mime = format.getString(MediaFormat.KEY_MIME)
                ?: error("The audio track has no decoder MIME type.")
            val durationUs = (if (format.containsKey(MediaFormat.KEY_DURATION)) {
                format.getLong(MediaFormat.KEY_DURATION)
            } else {
                readAudioDurationUs(path)
            }).coerceAtLeast(1L)
            var sampleRate = if (format.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            } else {
                44100
            }
            var channels = if (format.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            } else {
                1
            }
            var pcmEncoding = if (Build.VERSION.SDK_INT >= 24 &&
                format.containsKey(MediaFormat.KEY_PCM_ENCODING)
            ) {
                format.getInteger(MediaFormat.KEY_PCM_ENCODING)
            } else {
                AudioFormat.ENCODING_PCM_16BIT
            }
            val peaks = DoubleArray(samples)
            var expectedFrames = (durationUs.toDouble() * sampleRate / 1_000_000.0)
                .toLong()
                .coerceAtLeast(1L)
            var frameIndex = 0L

            extractor.selectTrack(audioTrack)
            val activeDecoder = MediaCodec.createDecoderByType(mime)
            decoder = activeDecoder
            activeDecoder.configure(format, null, null, 0)
            activeDecoder.start()
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false
            while (!outputDone) {
                if (!inputDone) {
                    val inputIndex = activeDecoder.dequeueInputBuffer(10_000)
                    if (inputIndex >= 0) {
                        val inputBuffer = activeDecoder.getInputBuffer(inputIndex)
                            ?: error("Audio decoder returned an empty input buffer.")
                        val sampleTimeUs = extractor.sampleTime
                        if (sampleTimeUs < 0L) {
                            activeDecoder.queueInputBuffer(
                                inputIndex,
                                0,
                                0,
                                durationUs,
                                MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                            )
                            inputDone = true
                        } else {
                            val size = extractor.readSampleData(inputBuffer, 0)
                            if (size < 0) {
                                activeDecoder.queueInputBuffer(
                                    inputIndex,
                                    0,
                                    0,
                                    durationUs,
                                    MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                                )
                                inputDone = true
                            } else {
                                activeDecoder.queueInputBuffer(
                                    inputIndex,
                                    0,
                                    size,
                                    sampleTimeUs,
                                    extractor.sampleFlags,
                                )
                                extractor.advance()
                            }
                        }
                    }
                }

                when (val outputIndex = activeDecoder.dequeueOutputBuffer(info, 10_000)) {
                    MediaCodec.INFO_TRY_AGAIN_LATER -> Unit
                    MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val outputFormat = activeDecoder.outputFormat
                        sampleRate = outputFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        channels = outputFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        pcmEncoding = if (Build.VERSION.SDK_INT >= 24 &&
                            outputFormat.containsKey(MediaFormat.KEY_PCM_ENCODING)
                        ) {
                            outputFormat.getInteger(MediaFormat.KEY_PCM_ENCODING)
                        } else {
                            AudioFormat.ENCODING_PCM_16BIT
                        }
                        expectedFrames = (durationUs.toDouble() * sampleRate / 1_000_000.0)
                            .toLong()
                            .coerceAtLeast(1L)
                    }
                    else -> if (outputIndex >= 0) {
                        val endOfStream =
                            info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                        if (info.size > 0 &&
                            info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0
                        ) {
                            val buffer = activeDecoder.getOutputBuffer(outputIndex)
                                ?: error("Audio decoder returned an empty PCM buffer.")
                            buffer.order(ByteOrder.LITTLE_ENDIAN)
                            val bytesPerSample = when (pcmEncoding) {
                                AudioFormat.ENCODING_PCM_8BIT -> 1
                                AudioFormat.ENCODING_PCM_16BIT -> 2
                                AudioFormat.ENCODING_PCM_FLOAT -> 4
                                AudioFormat.ENCODING_PCM_24BIT_PACKED -> 3
                                AudioFormat.ENCODING_PCM_32BIT -> 4
                                else -> error("Unsupported decoded PCM encoding: $pcmEncoding.")
                            }
                            val frameBytes = bytesPerSample * channels.coerceAtLeast(1)
                            val end = info.offset + info.size
                            var offset = info.offset
                            while (offset + frameBytes <= end) {
                                var peak = 0.0
                                for (channel in 0 until channels.coerceAtLeast(1)) {
                                    val sampleOffset = offset + channel * bytesPerSample
                                    val value = when (pcmEncoding) {
                                        AudioFormat.ENCODING_PCM_8BIT ->
                                            ((buffer.get(sampleOffset).toInt() and 0xff) - 128) / 128.0
                                        AudioFormat.ENCODING_PCM_16BIT ->
                                            buffer.getShort(sampleOffset).toDouble() / 32768.0
                                        AudioFormat.ENCODING_PCM_FLOAT ->
                                            buffer.getFloat(sampleOffset).toDouble()
                                        AudioFormat.ENCODING_PCM_24BIT_PACKED -> {
                                            val raw = (buffer.get(sampleOffset).toInt() and 0xff) or
                                                ((buffer.get(sampleOffset + 1).toInt() and 0xff) shl 8) or
                                                ((buffer.get(sampleOffset + 2).toInt() and 0xff) shl 16)
                                            val signed = if (raw and 0x800000 != 0) {
                                                raw or -0x1000000
                                            } else {
                                                raw
                                            }
                                            signed / 8388608.0
                                        }
                                        AudioFormat.ENCODING_PCM_32BIT ->
                                            buffer.getInt(sampleOffset) / 2147483648.0
                                        else -> 0.0
                                    }
                                    peak = maxOf(peak, abs(value).coerceIn(0.0, 1.0))
                                }
                                val bucket = (frameIndex.toDouble() * samples / expectedFrames)
                                    .toInt()
                                    .coerceIn(0, samples - 1)
                                peaks[bucket] = maxOf(peaks[bucket], peak)
                                frameIndex++
                                offset += frameBytes
                            }
                        }
                        activeDecoder.releaseOutputBuffer(outputIndex, false)
                        outputDone = endOfStream
                    }
                }
            }
            val result = peaks.toList()
            synchronized(audioWaveformCache) { audioWaveformCache[cacheKey] = result }
            return result
        } finally {
            try {
                decoder?.stop()
            } catch (_: Exception) {
            }
            try {
                decoder?.release()
            } catch (_: Exception) {
            }
            extractor.release()
            descriptor?.close()
        }
    }

    private fun readAudioDurationUs(path: String): Long {
        val retriever = MediaMetadataRetriever()
        return try {
            val uri = Uri.parse(path)
            when (uri.scheme) {
                "content" -> retriever.setDataSource(this, uri)
                "file" -> retriever.setDataSource(uri.path ?: path)
                else -> retriever.setDataSource(path)
            }
            (retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull() ?: 1L) * 1000L
        } finally {
            retriever.release()
        }
    }

    private fun downloadAndInstallApk(apkUrl: String, result: MethodChannel.Result) {
        thread {
            try {
                val url = URL(apkUrl)
                require(url.protocol == "https" && url.host.equals("github.com", ignoreCase = true)) {
                    "APK updates must be downloaded from GitHub Releases."
                }

                val apkFile = File(cacheDir, "update.apk")
                val connection = (url.openConnection() as HttpURLConnection).apply {
                    connectTimeout = 15000
                    readTimeout = 30000
                    instanceFollowRedirects = true
                }
                try {
                    if (connection.responseCode !in 200..299) {
                        throw java.io.IOException("APK download returned HTTP ${connection.responseCode}.")
                    }
                    connection.inputStream.use { input ->
                        FileOutputStream(apkFile).use { output -> input.copyTo(output) }
                    }
                    if (apkFile.length() == 0L) {
                        throw java.io.IOException("The downloaded APK is empty.")
                    }
                } finally {
                    connection.disconnect()
                }

                runOnUiThread {
                    try {
                        val apkUri: Uri = FileProvider.getUriForFile(
                            this,
                            "$packageName.fileprovider",
                            apkFile
                        )
                        val installIntent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(apkUri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        startActivity(installIntent)
                        result.success(null)
                    } catch (error: Exception) {
                        result.error("APK_INSTALL_FAILED", error.message, null)
                    }
                }
            } catch (error: Exception) {
                runOnUiThread {
                    result.error("APK_DOWNLOAD_FAILED", error.message, null)
                }
            }
        }
    }

    private fun extractFrames(videoPath: String, outDir: String, count: Int): List<String> {
        val out = mutableListOf<String>()
        val dir = File(outDir)
        if (!dir.exists() && !dir.mkdirs()) {
            throw IllegalStateException("Could not create the thumbnail cache directory.")
        }
        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(videoPath)
            val durMs = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 10000L
            val safeDurUs = (durMs.coerceAtLeast(500L)) * 1000L
            val hash = videoPath.hashCode().toString()
            for (i in 0 until count) {
                val f = File(dir, "thumb_${hash}_$i.jpg")
                if (f.exists() && f.length() > 500) {
                    out.add(f.absolutePath)
                    continue
                }
                val tUs = (safeDurUs * i) / count.coerceAtLeast(1)
                val bmp = retriever.getFrameAtTime(tUs, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                if (bmp != null) {
                    val scaled = Bitmap.createScaledBitmap(bmp, 160, 90, true)
                    FileOutputStream(f).use { fos ->
                        scaled.compress(Bitmap.CompressFormat.JPEG, 75, fos)
                    }
                    if (scaled != bmp) scaled.recycle()
                    bmp.recycle()
                    out.add(f.absolutePath)
                }
            }
            if (out.isEmpty()) {
                throw IllegalStateException("Android could not extract a frame from the selected video.")
            }
        } finally {
            retriever.release()
        }
        return out
    }

    private fun stopAllAudio() {
        stopSynth = true
        try {
            mediaPlayer?.stop()
            mediaPlayer?.release()
        } catch (_: Exception) {}
        mediaPlayer = null
    }

    private fun playPreview(id: String, isSfx: Boolean, category: String, filePath: String) {
        stopAllAudio()
        if (filePath.isNotEmpty() && File(filePath).exists()) {
            try {
                mediaPlayer = MediaPlayer().apply {
                    setDataSource(filePath)
                    prepare()
                    start()
                }
                return
            } catch (_: Exception) {}
        }
        stopSynth = false
        thread {
            val sr = 22050
            val durSec = if (isSfx) 1.1 else 2.8
            val n = (sr * durSec).toInt()
            val buf = ShortArray(n)
            val seed = id.hashCode()
            val rnd = Random(seed)
            val cat = category.lowercase()
            val baseFreq = 180.0 + ((seed and 0xFF) % 140)

            for (i in 0 until n) {
                if (stopSynth) break
                val t = i.toDouble() / sr
                val env = if (isSfx) {
                    if (cat.contains("riser")) (t / durSec) else exp(-t * 3.5)
                } else {
                    val fadeIn = (t / 0.15).coerceAtMost(1.0)
                    val fadeOut = ((durSec - t) / 0.35).coerceIn(0.0, 1.0)
                    fadeIn * fadeOut
                }
                val sample = when {
                    isSfx && (cat.contains("whoosh") || cat.contains("nature")) -> {
                        val mod = sin(2.0 * PI * 1.2 * t)
                        (rnd.nextDouble() * 2.0 - 1.0) * (0.4 + 0.6 * kotlin.math.abs(mod))
                    }
                    isSfx && cat.contains("impact") -> {
                        val freq = 110.0 * exp(-t * 6.0) + 38.0
                        sin(2.0 * PI * freq * t)
                    }
                    isSfx && cat.contains("riser") -> {
                        val freq = 140.0 + t * 720.0
                        sin(2.0 * PI * freq * t) * 0.7 + (rnd.nextDouble() * 2.0 - 1.0) * 0.2
                    }
                    isSfx -> {
                        val freq = baseFreq * (1.0 + 0.5 * exp(-t * 10.0))
                        sin(2.0 * PI * freq * t)
                    }
                    else -> {
                        // Warm 3-note chord progression preview for Music tracks
                        val step = (t / 0.7).toInt() % 4
                        val mult = when (step) {
                            1 -> 1.122
                            2 -> 1.259
                            3 -> 1.498
                            else -> 1.0
                        }
                        val f = baseFreq * mult
                        0.45 * sin(2.0 * PI * f * t) +
                            0.30 * sin(2.0 * PI * f * 1.25 * t) +
                            0.25 * sin(2.0 * PI * f * 1.5 * t)
                    }
                }
                buf[i] = (sample * env * 18000.0).toInt().coerceIn(-32767, 32767).toShort()
            }

            if (stopSynth) return@thread
            val minBuf = AudioTrack.getMinBufferSize(sr, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
            val track = AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                        .build()
                )
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setSampleRate(sr)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                        .build()
                )
                .setBufferSizeInBytes(maxOf(minBuf, buf.size * 2))
                .setTransferMode(AudioTrack.MODE_STATIC)
                .build()
            try {
                track.write(buf, 0, buf.size)
                track.play()
                val endMs = System.currentTimeMillis() + (durSec * 1000).toLong()
                while (!stopSynth && System.currentTimeMillis() < endMs) {
                    Thread.sleep(40)
                }
                track.stop()
            } catch (_: Exception) {
            } finally {
                track.release()
            }
        }
    }
}
