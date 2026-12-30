package com.jravey.copilotusage.widget

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.widget.RemoteViews
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import com.jravey.copilotusage.R
import com.jravey.copilotusage.data.UsageRepository
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.concurrent.TimeUnit
import kotlin.math.min

class UsageWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        appWidgetIds.forEach { updateWidget(context, appWidgetManager, it) }
    }

    override fun onEnabled(context: Context) {
        schedulePeriodicRefresh(context)
    }

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)
        if (intent.action == ACTION_REFRESH) {
            WorkManager.getInstance(context).enqueue(OneTimeWorkRequestBuilder<RefreshWidgetWorker>().build())
        }
    }

    companion object {
        const val ACTION_REFRESH = "com.jravey.copilotusage.action.REFRESH_WIDGET"
        private const val PERIODIC_WORK = "copilot_usage_widget_refresh"

        fun schedulePeriodicRefresh(context: Context) {
            val request = PeriodicWorkRequestBuilder<RefreshWidgetWorker>(15, TimeUnit.MINUTES)
                .setConstraints(Constraints(requiredNetworkType = NetworkType.CONNECTED))
                .build()
            WorkManager.getInstance(context).enqueueUniquePeriodicWork(
                PERIODIC_WORK,
                ExistingPeriodicWorkPolicy.KEEP,
                request,
            )
        }

        fun updateAll(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val ids = manager.getAppWidgetIds(ComponentName(context, UsageWidgetProvider::class.java))
            ids.forEach { updateWidget(context, manager, it) }
        }

        private fun updateWidget(context: Context, manager: AppWidgetManager, id: Int) {
            val snapshot = UsageRepository(context).snapshot()
            val views = RemoteViews(context.packageName, R.layout.widget_usage)
            if (snapshot == null) {
                views.setTextViewText(R.id.widget_used, "—")
                views.setTextViewText(R.id.widget_total, "Total usage")
                views.setTextViewText(R.id.widget_detail, "Open the app to set up")
                views.setProgressBar(R.id.widget_progress, 10_000, 0, false)
            } else {
                val percent = min(snapshot.percent, 999)
                views.setTextViewText(R.id.widget_used, "${snapshot.percent}%")
                views.setTextViewText(
                    R.id.widget_total,
                    "${formatCredits(snapshot.used)} / ${formatCredits(snapshot.allowance)}",
                )
                views.setTextViewText(
                    R.id.widget_detail,
                    "today ${formatCredits(snapshot.today)} · updated ${
                        DateTimeFormatter.ofPattern("h:mm a").withZone(ZoneId.systemDefault())
                            .format(Instant.ofEpochSecond(snapshot.updatedAt))
                    }",
                )
                views.setProgressBar(R.id.widget_progress, 10_000, min(percent * 100, 10_000), false)
            }
            val refreshIntent = Intent(context, UsageWidgetProvider::class.java).setAction(ACTION_REFRESH)
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            val pendingIntent = PendingIntent.getBroadcast(context, id, refreshIntent, flags)
            views.setOnClickPendingIntent(R.id.widget_used, pendingIntent)
            views.setOnClickPendingIntent(R.id.widget_title, pendingIntent)
            views.setOnClickPendingIntent(R.id.widget_total, pendingIntent)
            views.setOnClickPendingIntent(R.id.widget_progress, pendingIntent)
            manager.updateAppWidget(id, views)
        }

        private fun formatCredits(value: Double): String =
            if (value > 0 && value < 10) String.format("%.1f", value) else String.format("%,.0f", value)
    }
}
