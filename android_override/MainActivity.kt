package com.executor.studio

import android.graphics.Bitmap
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.media.MediaMetadataRetriever
import android.media.MediaPlayer
import android.net.Uri
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import androidx.core.content.FileProvider
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import kotlin.concurrent.thread
import kotlin.math.PI
import kotlin.math.exp
import kotlin.math.sin
import kotlin.random.Random

class MainActivity : FlutterActivity() {
    private val channelName = "executer_pro/media"
    private val exportProgressChannelName = "executer_pro/export_progress"
    private var mediaPlayer: MediaPlayer? = null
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
                            val durationSec = getMediaDurationSec(path)
                            runOnUiThread { result.success(durationSec) }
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
                        thread {
                            val paths = extractFrames(videoPath, outDir, count)
                            runOnUiThread { result.success(paths) }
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

    private fun getMediaDurationSec(path: String): Double {
        if (path.isBlank()) return 0.0
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(path)
            val durMs = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull()
                ?: return 0.0
            durMs.coerceAtLeast(0L) / 1000.0
        } catch (_: Exception) {
            0.0
        } finally {
            try {
                retriever.release()
            } catch (_: Exception) {
            }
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
        if (!dir.exists()) dir.mkdirs()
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
        } catch (_: Exception) {
        } finally {
            try { retriever.release() } catch (_: Exception) {}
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
