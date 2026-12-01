package com.iker.sonda

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.Context
import android.os.Build
import androidx.annotation.RequiresApi
import java.io.File
import java.io.PrintWriter
import java.io.StringWriter

/// When Sonda closes by itself (an error, a native crash, Android saying
/// "no responde", or killed for memory), the next start can say why, so
/// Iker can copy it and send it. Channel "sonda/device", method "lastClose".
object CrashReport {
    private const val FILE = "ultimo-cierre.txt"
    @Volatile private var installed = false

    /// Keeps the full text of any Java/Kotlin error that would close the app
    /// (Android itself only keeps its name).
    fun install(context: Context) {
        if (installed) return
        installed = true
        val app = context.applicationContext
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, error ->
            try {
                val text = StringWriter()
                error.printStackTrace(PrintWriter(text))
                File(app.filesDir, FILE).writeText(
                    "${System.currentTimeMillis()}\n" +
                        "Hilo: ${thread.name}\n${text.toString().take(12000)}"
                )
            } catch (e: Throwable) {
                // Nothing else can be done while the app is closing.
            }
            previous?.uncaughtException(thread, error)
        }
    }

    /// The last time Sonda closed by itself: {when, reason, text}, or null.
    fun last(context: Context): Map<String, Any>? {
        var whenMs = 0L
        var reason = ""
        var text = ""
        // A Java/Kotlin error, with its full trace.
        val file = File(context.filesDir, FILE)
        if (file.isFile) {
            val lines = file.readText()
            val nl = lines.indexOf('\n')
            whenMs = lines.substring(0, maxOf(0, nl)).toLongOrNull() ?: file.lastModified()
            reason = "un error de Android"
            text = lines.substring(nl + 1)
        }
        // What Android recorded about the last exits (native crashes, "no
        // responde", memory), if it is newer.
        if (Build.VERSION.SDK_INT >= 30) {
            val am = context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
            val exits = try {
                am.getHistoricalProcessExitReasons(context.packageName, 0, 8)
            } catch (e: Throwable) {
                emptyList()
            }
            val bad = exits.firstOrNull { worth(it) }
            if (bad != null && bad.timestamp > whenMs + 2000) {
                whenMs = bad.timestamp
                reason = describe(bad)
                text = "Motivo: ${bad.reason} (${bad.description ?: "sin descripción"}), " +
                    "importancia ${bad.importance}, memoria ${bad.pss / 1024} MB\n" +
                    trace(bad)
            } else if (bad != null && reason.isNotEmpty() && bad.timestamp >= whenMs - 5000) {
                text = "Android: ${bad.reason} (${bad.description ?: ""})\n$text"
            }
        }
        if (whenMs == 0L) return null
        val head = "Sonda ${version(context)} · Android ${Build.VERSION.RELEASE} " +
            "(API ${Build.VERSION.SDK_INT}) · ${Build.MANUFACTURER} ${Build.MODEL}\n"
        return mapOf("when" to whenMs, "reason" to reason, "text" to (head + text).take(8000))
    }

    @RequiresApi(30)
    private fun worth(e: ApplicationExitInfo): Boolean = when (e.reason) {
        ApplicationExitInfo.REASON_CRASH,
        ApplicationExitInfo.REASON_CRASH_NATIVE,
        ApplicationExitInfo.REASON_ANR,
        ApplicationExitInfo.REASON_INITIALIZATION_FAILURE -> true
        // Killed for memory while it was on screen or playing.
        ApplicationExitInfo.REASON_LOW_MEMORY,
        ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE ->
            e.importance <= ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND_SERVICE
        else -> false
    }

    @RequiresApi(30)
    private fun describe(e: ApplicationExitInfo): String = when (e.reason) {
        ApplicationExitInfo.REASON_CRASH -> "un error de Android"
        ApplicationExitInfo.REASON_CRASH_NATIVE -> "un fallo interno"
        ApplicationExitInfo.REASON_ANR -> "«no responde»"
        ApplicationExitInfo.REASON_INITIALIZATION_FAILURE -> "un fallo al arrancar"
        else -> "falta de memoria"
    }

    /// The useful part of Android's report: the main thread of a "no
    /// responde", or the readable lines of a native crash.
    @RequiresApi(30)
    private fun trace(e: ApplicationExitInfo): String {
        val bytes = try {
            e.traceInputStream?.use { s ->
                val out = java.io.ByteArrayOutputStream()
                val buf = ByteArray(16384)
                while (out.size() < 262144) {
                    val n = s.read(buf)
                    if (n < 0) break
                    out.write(buf, 0, n)
                }
                out.toByteArray()
            }
        } catch (e: Throwable) {
            null
        } ?: return ""
        if (e.reason == ApplicationExitInfo.REASON_ANR) {
            val all = String(bytes)
            val main = all.indexOf("\"main\"")
            return all.substring(maxOf(0, main)).take(5000)
        }
        // Native crash (a binary report since Android 12): its words.
        val words = StringBuilder()
        val run = StringBuilder()
        for (b in bytes) {
            val c = b.toInt() and 0xff
            if (c in 32..126) {
                run.append(c.toChar())
            } else {
                if (run.length >= 6) words.append(run).append('\n')
                run.setLength(0)
            }
            if (words.length > 5000) break
        }
        return words.toString()
    }

    private fun version(context: Context): String = try {
        context.packageManager.getPackageInfo(context.packageName, 0).versionName ?: ""
    } catch (e: Throwable) {
        ""
    }
}
