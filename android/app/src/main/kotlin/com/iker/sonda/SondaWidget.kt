package com.iker.sonda

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.view.KeyEvent
import android.view.View
import android.widget.RemoteViews
import com.ryanheise.audioservice.MediaButtonReceiver
import java.io.File

/**
 * Home screen widget: cover, title, artist and previous / play-pause /
 * next. The app sends what is playing through the "sonda/widget" channel
 * (saved here so the widget can redraw itself at any time); the buttons
 * are media button presses, handled by the player like headphone buttons.
 */
class SondaWidget : AppWidgetProvider() {

    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        for (id in ids) manager.updateAppWidget(id, views(context))
    }

    companion object {
        private const val PREFS = "sonda_widget"

        /** Saves the current song and redraws every Sonda widget. */
        fun save(context: Context, title: String, artist: String, playing: Boolean, cover: String?) {
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
                .putString("title", title)
                .putString("artist", artist)
                .putBoolean("playing", playing)
                .putString("cover", cover ?: "")
                .apply()
            refresh(context)
        }

        fun refresh(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val ids = manager.getAppWidgetIds(ComponentName(context, SondaWidget::class.java))
            if (ids.isEmpty()) return
            val v = views(context)
            for (id in ids) manager.updateAppWidget(id, v)
        }

        private fun views(context: Context): RemoteViews {
            val p = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val title = p.getString("title", "") ?: ""
            val artist = p.getString("artist", "") ?: ""
            val playing = p.getBoolean("playing", false)
            val cover = p.getString("cover", "") ?: ""
            val v = RemoteViews(context.packageName, R.layout.sonda_widget)
            v.setTextViewText(R.id.widget_title, if (title.isEmpty()) "Sonda" else title)
            v.setTextViewText(R.id.widget_artist, if (title.isEmpty()) "Toca para abrir" else artist)
            val bmp = if (cover.isNotEmpty() && File(cover).exists()) decode(cover) else null
            if (bmp != null) {
                v.setImageViewBitmap(R.id.widget_cover, bmp)
            } else {
                v.setImageViewResource(R.id.widget_cover, R.mipmap.ic_launcher)
            }
            v.setImageViewResource(
                R.id.widget_play,
                if (playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play
            )
            v.setOnClickPendingIntent(R.id.widget_prev, media(context, KeyEvent.KEYCODE_MEDIA_PREVIOUS, 1))
            v.setOnClickPendingIntent(R.id.widget_play, media(context, KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE, 2))
            v.setOnClickPendingIntent(R.id.widget_next, media(context, KeyEvent.KEYCODE_MEDIA_NEXT, 3))
            val open = context.packageManager.getLaunchIntentForPackage(context.packageName)
            if (open != null) {
                v.setOnClickPendingIntent(
                    R.id.widget_root,
                    PendingIntent.getActivity(
                        context, 0, open,
                        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                    )
                )
            }
            v.setViewVisibility(R.id.widget_controls, View.VISIBLE)
            return v
        }

        private fun decode(path: String) = try {
            val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(path, o)
            var sample = 1
            while (o.outWidth / (sample * 2) >= 192 && o.outHeight / (sample * 2) >= 192) sample *= 2
            BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = sample })
        } catch (e: Exception) {
            null
        }

        private fun media(context: Context, code: Int, request: Int): PendingIntent {
            val i = Intent(Intent.ACTION_MEDIA_BUTTON).apply {
                component = ComponentName(context, MediaButtonReceiver::class.java)
                putExtra(Intent.EXTRA_KEY_EVENT, KeyEvent(KeyEvent.ACTION_DOWN, code))
            }
            return PendingIntent.getBroadcast(
                context, request, i,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        }
    }
}
