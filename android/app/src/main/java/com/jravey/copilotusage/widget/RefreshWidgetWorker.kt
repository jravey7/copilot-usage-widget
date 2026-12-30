package com.jravey.copilotusage.widget

import android.content.Context
import androidx.work.CoroutineWorker
import androidx.work.WorkerParameters
import com.jravey.copilotusage.data.UsageRepository

class RefreshWidgetWorker(
    appContext: Context,
    parameters: WorkerParameters,
) : CoroutineWorker(appContext, parameters) {
    override suspend fun doWork(): Result {
        val repository = UsageRepository(applicationContext)
        if (!repository.hasToken()) {
            UsageWidgetProvider.updateAll(applicationContext)
            return Result.success()
        }
        return runCatching {
            repository.refresh()
            UsageWidgetProvider.updateAll(applicationContext)
            Result.success()
        }.getOrElse { Result.retry() }
    }
}
