package com.iker.sonda

import android.Manifest
import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

// AudioServiceActivity keeps the Flutter engine alive for background playback.
class MainActivity : AudioServiceActivity() {
    private fun installApk(apk: java.io.File) {
        val installer = packageManager.packageInstaller
        val params = android.content.pm.PackageInstaller.SessionParams(
            android.content.pm.PackageInstaller.SessionParams.MODE_FULL_INSTALL
        )
        params.setAppPackageName(packageName)
        val id = installer.createSession(params)
        installer.openSession(id).use { session ->
            apk.inputStream().use { input ->
                session.openWrite("sonda.apk", 0, apk.length()).use { out ->
                    input.copyTo(out)
                    session.fsync(out)
                }
            }
            val flags = android.app.PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= 31) android.app.PendingIntent.FLAG_MUTABLE else 0)
            val pending = android.app.PendingIntent.getBroadcast(
                this, id, Intent(this, InstallReceiver::class.java), flags
            )
            session.commit(pending.intentSender)
        }
    }

    private val executor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    // Media permission for the Downloads watcher (no plugin needed).
    private val permissionRequest = 7401
    private var pendingPermission: MethodChannel.Result? = null

    private fun mediaPermissions(): Array<String> =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU)
            arrayOf(Manifest.permission.READ_MEDIA_AUDIO, Manifest.permission.READ_MEDIA_VIDEO)
        else
            arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)

    private fun hasMediaPermission(): Boolean =
        mediaPermissions().any { checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != permissionRequest) return
        val result = pendingPermission ?: return
        pendingPermission = null
        val granted = hasMediaPermission()
        // Denied and the system will not ask again: only the settings help.
        val permanent = !granted && permissions.none { shouldShowRequestPermissionRationale(it) }
        result.success(mapOf("granted" to granted, "permanent" to permanent))
    }

    /// Still frames spread from 10 % to 90 % of a video, as JPEG.
    private fun grabFrames(input: String, count: Int): List<ByteArray> {
        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(input)
            val durMs = retriever.extractMetadata(
                MediaMetadataRetriever.METADATA_KEY_DURATION
            )?.toLongOrNull() ?: 0L
            val out = ArrayList<ByteArray>()
            for (i in 0 until count) {
                val f = 0.1 + 0.8 * (i + 0.5) / count
                val us = (durMs * f * 1000).toLong()
                val bmp: Bitmap = (if (Build.VERSION.SDK_INT >= 27)
                    retriever.getScaledFrameAtTime(
                        us, MediaMetadataRetriever.OPTION_CLOSEST_SYNC, 960, 960
                    )
                else
                    retriever.getFrameAtTime(us, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                ) ?: continue
                val stream = ByteArrayOutputStream()
                bmp.compress(Bitmap.CompressFormat.JPEG, 90, stream)
                bmp.recycle()
                out.add(stream.toByteArray())
            }
            return out
        } finally {
            try {
                retriever.release()
            } catch (e: Exception) {
            }
        }
    }

    /// One exact frame at [ms], as JPEG (the cover chosen by hand).
    private fun grabFrameAt(input: String, ms: Long): ByteArray? {
        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(input)
            val us = ms * 1000
            val bmp: Bitmap = (if (Build.VERSION.SDK_INT >= 27)
                retriever.getScaledFrameAtTime(
                    us, MediaMetadataRetriever.OPTION_CLOSEST, 1280, 1280
                )
            else
                retriever.getFrameAtTime(us, MediaMetadataRetriever.OPTION_CLOSEST)
            ) ?: return null
            val stream = ByteArrayOutputStream()
            bmp.compress(Bitmap.CompressFormat.JPEG, 92, stream)
            bmp.recycle()
            return stream.toByteArray()
        } finally {
            try {
                retriever.release()
            } catch (e: Exception) {
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        // Before anything else: if Sonda closes by itself, the next start
        // can tell why (see CrashReport).
        CrashReport.install(applicationContext)
        super.configureFlutterEngine(flutterEngine)
        // Unplugged headphones and calls, for when the music plays
        // alongside other apps (see AudioWatch).
        AudioWatch.attach(
            applicationContext,
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "sonda/audio"),
        )
        // Where the sound comes out, so each output keeps its own sound.
        OutputWatch.attach(
            applicationContext,
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "sonda/output"),
        )
        // What is playing, for the home screen widget.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "sonda/widget")
            .setMethodCallHandler { call, result ->
                if (call.method != "update") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                try {
                    SondaWidget.save(
                        applicationContext,
                        call.argument<String>("title") ?: "",
                        call.argument<String>("artist") ?: "",
                        call.argument<Boolean>("playing") ?: false,
                        call.argument<String>("cover")
                    )
                    result.success(null)
                } catch (e: Exception) {
                    result.error("widget", e.message, null)
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "sonda/media")
            .setMethodCallHandler { call, result ->
                if (call.method == "frameAt") {
                    val input = call.argument<String>("input")
                    val ms = call.argument<Number>("ms")?.toLong() ?: 0L
                    if (input == null) {
                        result.error("args", "input required", null)
                        return@setMethodCallHandler
                    }
                    executor.execute {
                        try {
                            val frame = grabFrameAt(input, ms)
                            mainHandler.post { result.success(frame) }
                        } catch (e: Exception) {
                            mainHandler.post { result.error("frameAt", e.message, null) }
                        }
                    }
                    return@setMethodCallHandler
                }
                if (call.method != "frames") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val input = call.argument<String>("input")
                val count = call.argument<Int>("count") ?: 8
                if (input == null) {
                    result.error("args", "input required", null)
                    return@setMethodCallHandler
                }
                executor.execute {
                    try {
                        val frames = grabFrames(input, count)
                        mainHandler.post { result.success(frames) }
                    } catch (e: Exception) {
                        mainHandler.post { result.error("frames", e.message, null) }
                    }
                }
            }
        // Updates: hands the downloaded apk to Android's installer, which
        // asks the person to confirm (see InstallReceiver).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "sonda/update")
            .setMethodCallHandler { call, result ->
                if (call.method != "install") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val path = call.argument<String>("path")
                if (path == null) {
                    result.error("install", "no path", null)
                    return@setMethodCallHandler
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                    !packageManager.canRequestPackageInstalls()
                ) {
                    startActivity(
                        Intent(
                            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                            Uri.parse("package:$packageName")
                        )
                    )
                    result.success("permission")
                    return@setMethodCallHandler
                }
                executor.execute {
                    try {
                        installApk(java.io.File(path))
                        mainHandler.post { result.success("started") }
                    } catch (e: Exception) {
                        mainHandler.post { result.error("install", e.message, null) }
                    }
                }
            }
        // How capable the phone is, for the automatic light mode.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "sonda/device")
            .setMethodCallHandler { call, result ->
                if (call.method == "network") {
                    // Whether there is internet, and whether it is paid by
                    // the megabyte (mobile data) or not (wifi).
                    val cm = getSystemService(Context.CONNECTIVITY_SERVICE)
                        as android.net.ConnectivityManager
                    val caps = cm.getNetworkCapabilities(cm.activeNetwork)
                    result.success(
                        mapOf(
                            "online" to (caps?.hasCapability(
                                android.net.NetworkCapabilities.NET_CAPABILITY_INTERNET
                            ) == true),
                            "metered" to cm.isActiveNetworkMetered,
                        )
                    )
                    return@setMethodCallHandler
                }
                if (call.method == "lastClose") {
                    executor.execute {
                        val last = try {
                            CrashReport.last(applicationContext)
                        } catch (e: Throwable) {
                            null
                        }
                        mainHandler.post { result.success(last) }
                    }
                    return@setMethodCallHandler
                }
                if (call.method != "info") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val am = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                val mem = ActivityManager.MemoryInfo()
                am.getMemoryInfo(mem)
                result.success(
                    mapOf(
                        "totalMem" to mem.totalMem,
                        "lowRam" to am.isLowRamDevice,
                        "cores" to Runtime.getRuntime().availableProcessors(),
                        "sdk" to Build.VERSION.SDK_INT,
                    )
                )
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "sonda/downloads")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasPermission" -> result.success(hasMediaPermission())
                    "requestPermission" -> {
                        if (hasMediaPermission()) {
                            result.success(mapOf("granted" to true, "permanent" to false))
                        } else if (pendingPermission != null) {
                            result.error("busy", "ya se está pidiendo", null)
                        } else {
                            pendingPermission = result
                            requestPermissions(mediaPermissions(), permissionRequest)
                        }
                    }
                    "openSettings" -> {
                        startActivity(
                            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                                .setData(Uri.fromParts("package", packageName, null))
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        )
                        result.success(null)
                    }
                    "scan" -> executor.execute {
                        try {
                            val list = DownloadsScanner.scan(applicationContext)
                            mainHandler.post { result.success(list) }
                        } catch (e: Exception) {
                            mainHandler.post { result.error("scan", e.message, null) }
                        }
                    }
                    "copy" -> {
                        val uri = call.argument<String>("uri")
                        val dest = call.argument<String>("dest")
                        if (uri == null || dest == null) {
                            result.error("args", "uri/dest required", null)
                            return@setMethodCallHandler
                        }
                        executor.execute {
                            try {
                                val n = DownloadsScanner.copy(applicationContext, uri, dest)
                                mainHandler.post { result.success(n) }
                            } catch (e: Exception) {
                                mainHandler.post { result.error("copy", e.message, null) }
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "sonda/pcm")
            .setMethodCallHandler { call, result ->
                if (call.method != "decode" && call.method != "decodeSegment" &&
                    call.method != "decodeStereo"
                ) {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val segment = call.method == "decodeSegment"
                val startUs = (call.argument<Number>("startMs")?.toLong() ?: 0L) * 1000
                val durationUs = (call.argument<Number>("durationMs")?.toLong() ?: 0L) * 1000
                val input = call.argument<String>("input")
                val output = call.argument<String>("output")
                if (input == null || output == null) {
                    result.error("args", "input/output required", null)
                    return@setMethodCallHandler
                }
                executor.execute {
                    try {
                        val rate = if (segment) {
                            PcmDecoder.decode(input, output, startUs, durationUs, fullRate = true)
                        } else if (call.method == "decodeStereo") {
                            PcmDecoder.decode(input, output, stereo = true)
                        } else {
                            PcmDecoder.decode(input, output)
                        }
                        mainHandler.post { result.success(rate) }
                    } catch (e: Exception) {
                        mainHandler.post { result.error("decode", e.message, null) }
                    }
                }
            }

        // Fusion files: Media3 Transformer, on the main thread.
        val fusion = FusionRenderer(applicationContext)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "sonda/fusion")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "progress" -> result.success(fusion.progress())
                    "cancel" -> {
                        fusion.cancel()
                        result.success(null)
                    }
                    "render" -> {
                        fun num(name: String): Long = call.argument<Number>(name)?.toLong() ?: 0L
                        val wav = call.argument<String>("wav")
                        val output = call.argument<String>("output")
                        if (wav == null || output == null) {
                            result.error("args", "wav/output required", null)
                            return@setMethodCallHandler
                        }
                        val pieces = (call.argument<List<Map<String, Any?>>>("pieces") ?: emptyList())
                            .map {
                                FusionRenderer.Piece(
                                    path = it["path"] as String?,
                                    video = it["video"] as Boolean? ?: false,
                                    fromUs = (it["fromUs"] as Number?)?.toLong() ?: 0L,
                                    lengthUs = (it["lengthUs"] as Number?)?.toLong() ?: 0L,
                                )
                            }
                        val job = FusionRenderer.Job(
                            wav = wav,
                            output = output,
                            pieces = pieces,
                            durationUs = num("durationUs"),
                            width = num("width").toInt(),
                            height = num("height").toInt(),
                        )
                        try {
                            fusion.render(job) { level, error ->
                                if (level != null) {
                                    result.success(level)
                                } else {
                                    result.error("render", error, null)
                                }
                            }
                        } catch (e: Exception) {
                            result.error("render", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }
}
