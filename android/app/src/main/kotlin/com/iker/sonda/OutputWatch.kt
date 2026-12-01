package com.iker.sonda

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodChannel

/// Where the music comes out now (the phone's speaker, headphones with a
/// cable, a Bluetooth device such as the car or a speaker, USB), for the
/// sound settings that each output remembers. Channel "sonda/output":
/// "current" answers {key, name, kind}; "changed" tells Dart to ask again.
object OutputWatch {
    private var channel: MethodChannel? = null
    private var started = false
    private val main = Handler(Looper.getMainLooper())
    private val later = Handler(Looper.getMainLooper())

    fun attach(context: Context, ch: MethodChannel) {
        channel = ch
        val app = context.applicationContext
        ch.setMethodCallHandler { call, result ->
            if (call.method == "current") result.success(current(app)) else result.notImplemented()
        }
        if (started) return
        started = true
        val am = app.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        am.registerAudioDeviceCallback(object : AudioDeviceCallback() {
            override fun onAudioDevicesAdded(added: Array<out AudioDeviceInfo>?) = changed()
            override fun onAudioDevicesRemoved(removed: Array<out AudioDeviceInfo>?) = changed()
        }, main)
    }

    private fun changed() {
        // Android routes the sound a moment after it announces the device.
        later.removeCallbacksAndMessages(null)
        later.postDelayed({ channel?.invokeMethod("changed", null) }, 700)
    }

    private fun current(app: Context): Map<String, String> {
        val am = app.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        var device: AudioDeviceInfo? = null
        if (Build.VERSION.SDK_INT >= 33) {
            val media = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).build()
            device = am.getAudioDevicesForAttributes(media).firstOrNull()?.let { routed ->
                am.getDevices(AudioManager.GET_DEVICES_OUTPUTS).firstOrNull {
                    it.type == routed.type && it.address == routed.address
                } ?: am.getDevices(AudioManager.GET_DEVICES_OUTPUTS).firstOrNull { it.type == routed.type }
            }
        }
        if (device == null) {
            // Before Android 13: the most personal output that is there.
            val all = am.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
            device = rank.firstNotNullOfOrNull { type -> all.firstOrNull { it.type == type } }
        }
        return describe(device)
    }

    private val rank = buildList {
        add(AudioDeviceInfo.TYPE_BLUETOOTH_A2DP)
        if (Build.VERSION.SDK_INT >= 31) {
            add(AudioDeviceInfo.TYPE_BLE_HEADSET)
            add(AudioDeviceInfo.TYPE_BLE_SPEAKER)
        }
        add(AudioDeviceInfo.TYPE_USB_HEADSET)
        add(AudioDeviceInfo.TYPE_USB_DEVICE)
        add(AudioDeviceInfo.TYPE_WIRED_HEADPHONES)
        add(AudioDeviceInfo.TYPE_WIRED_HEADSET)
        add(AudioDeviceInfo.TYPE_HDMI)
        add(AudioDeviceInfo.TYPE_BUILTIN_SPEAKER)
    }

    private fun describe(d: AudioDeviceInfo?): Map<String, String> {
        val name = d?.productName?.toString()?.trim().orEmpty()
        fun named(kind: String, fallback: String) = mapOf(
            "key" to "$kind:${if (name.isEmpty()) fallback else name}",
            "name" to name.ifEmpty { fallback },
            "kind" to kind,
        )
        val ble = Build.VERSION.SDK_INT >= 31 && d != null &&
            (d.type == AudioDeviceInfo.TYPE_BLE_HEADSET || d.type == AudioDeviceInfo.TYPE_BLE_SPEAKER)
        return when {
            d == null -> mapOf("key" to "altavoz", "name" to "Altavoz del móvil", "kind" to "altavoz")
            d.type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP || ble -> named("bluetooth", "Bluetooth")
            d.type == AudioDeviceInfo.TYPE_USB_HEADSET || d.type == AudioDeviceInfo.TYPE_USB_DEVICE ->
                named("usb", "USB")
            d.type == AudioDeviceInfo.TYPE_WIRED_HEADPHONES || d.type == AudioDeviceInfo.TYPE_WIRED_HEADSET ->
                mapOf("key" to "cable", "name" to "Auriculares con cable", "kind" to "cable")
            d.type == AudioDeviceInfo.TYPE_HDMI -> named("hdmi", "HDMI")
            else -> mapOf("key" to "altavoz", "name" to "Altavoz del móvil", "kind" to "altavoz")
        }
    }
}
