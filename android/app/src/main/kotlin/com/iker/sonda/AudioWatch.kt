package com.iker.sonda

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.telephony.PhoneStateListener
import android.telephony.TelephonyManager
import io.flutter.plugin.common.MethodChannel

/// What Sonda must still notice when it plays alongside other apps, without
/// audio focus (then Android tells it nothing): headphones or Bluetooth
/// unplugged ("noisy") and phone or video calls ("call", true / false).
///
/// Sent on the "sonda/audio" channel. It is started once for the whole
/// process: the Flutter engine outlives the activity (background playback),
/// so a new activity only points it at the channel again.
object AudioWatch {
    private var channel: MethodChannel? = null
    private var started = false
    private var inCall = false
    private val main = Handler(Looper.getMainLooper())

    // Kept so the system does not drop the listener.
    @Suppress("DEPRECATION")
    private var phoneListener: PhoneStateListener? = null

    fun attach(context: Context, ch: MethodChannel) {
        channel = ch
        if (started) return
        started = true
        val app = context.applicationContext
        watchNoisy(app)
        watchCalls(app)
    }

    private fun send(method: String, arg: Any?) {
        main.post { channel?.invokeMethod(method, arg) }
    }

    private fun watchNoisy(app: Context) {
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(c: Context?, intent: Intent?) {
                if (intent?.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) {
                    send("noisy", null)
                }
            }
        }
        val filter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
        if (Build.VERSION.SDK_INT >= 33) {
            // A system broadcast: it still arrives with a non-exported
            // receiver.
            app.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            app.registerReceiver(receiver, filter)
        }
    }

    private fun callChanged(now: Boolean) {
        if (now == inCall) return
        inCall = now
        send("call", now)
    }

    private fun watchCalls(app: Context) {
        val am = app.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        if (Build.VERSION.SDK_INT >= 31) {
            // Ringing, in a phone call or in a WhatsApp-style call. Needs
            // no permission (the call state does on Android 12+).
            am.addOnModeChangedListener(app.mainExecutor) { mode ->
                callChanged(mode != AudioManager.MODE_NORMAL)
            }
            return
        }
        try {
            val tm = app.getSystemService(Context.TELEPHONY_SERVICE) as TelephonyManager
            @Suppress("DEPRECATION")
            val listener = object : PhoneStateListener() {
                @Deprecated("Deprecated in Java")
                override fun onCallStateChanged(state: Int, phoneNumber: String?) {
                    callChanged(state != TelephonyManager.CALL_STATE_IDLE)
                }
            }
            phoneListener = listener
            @Suppress("DEPRECATION")
            tm.listen(listener, PhoneStateListener.LISTEN_CALL_STATE)
        } catch (e: Exception) {
            // No telephony (a tablet): nothing to watch.
        }
    }
}
