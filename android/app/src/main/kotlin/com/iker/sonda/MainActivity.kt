package com.iker.sonda

import android.os.Handler
import android.os.Looper
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

// AudioServiceActivity keeps the Flutter engine alive for background playback.
class MainActivity : AudioServiceActivity() {
    private val executor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "sonda/downloads")
            .setMethodCallHandler { call, result ->
                when (call.method) {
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
                if (call.method != "decode") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val input = call.argument<String>("input")
                val output = call.argument<String>("output")
                if (input == null || output == null) {
                    result.error("args", "input/output required", null)
                    return@setMethodCallHandler
                }
                executor.execute {
                    try {
                        val rate = PcmDecoder.decode(input, output)
                        mainHandler.post { result.success(rate) }
                    } catch (e: Exception) {
                        mainHandler.post { result.error("decode", e.message, null) }
                    }
                }
            }
    }
}
