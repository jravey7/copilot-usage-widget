package com.jravey.copilotusage.data

import android.content.Context
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.time.Clock
import java.time.Instant
import java.time.YearMonth
import java.time.ZoneOffset
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.time.temporal.ChronoUnit
import kotlin.math.roundToInt

class UsageRepository(
    context: Context,
    private val clock: Clock = Clock.systemUTC(),
) {
    private val appContext = context.applicationContext
    private val preferences = appContext.getSharedPreferences("usage", Context.MODE_PRIVATE)
    private val tokenStore = SecureTokenStore(appContext)

    fun hasToken() = !tokenStore.load().isNullOrBlank()

    fun allowance() = preferences.getFloat("allowance", 7000f).toDouble()

    fun setConfiguration(token: String?, allowance: Double) {
        if (!token.isNullOrBlank()) tokenStore.save(token.trim())
        preferences.edit().putFloat("allowance", allowance.toFloat()).apply()
    }

    fun clearToken() = tokenStore.clear()

    suspend fun refresh(progress: (Int, Int) -> Unit = { _, _ -> }): UsageSnapshot =
        withContext(Dispatchers.IO) {
            val token = tokenStore.load() ?: error("Add a GitHub token in Settings.")
            val user = request(token, "/user")
            val login = user.getString("login")
            val now = ZonedDateTime.now(clock)
            val monthKey = now.format(DateTimeFormatter.ofPattern("yyyy-MM"))
            val base = "/users/$login/settings/billing/ai_credit/usage"
            val monthResponse = request(token, "$base?year=${now.year}&month=${now.monthValue}")
            val days = loadDays(login)
            val start = now.toLocalDate().minusDays(29)
            val staleLimit = now.toEpochSecond() - (48 * 60 * 60)
            val toFetch = (0..29).map { start.plusDays(it.toLong()) }
                .filter { date ->
                    val existing = days[date.toString()]
                    existing == null ||
                        existing.fetchedAt < staleLimit &&
                        !date.isBefore(now.toLocalDate().minusDays(3))
                }

            progress(0, toFetch.size)
            toFetch.forEachIndexed { index, date ->
                days[date.toString()] = parseDay(
                    date.toString(),
                    request(token, "$base?year=${date.year}&month=${date.monthValue}&day=${date.dayOfMonth}"),
                    now.toEpochSecond(),
                )
                progress(index + 1, toFetch.size)
            }
            saveDays(login, days)

            val month = parseUsage(monthResponse)
            val allowance = allowance()
            val monthStart = now.withDayOfMonth(1).truncatedTo(ChronoUnit.DAYS)
            val monthEnd = monthStart.plusMonths(1)
            val elapsed = ChronoUnit.SECONDS.between(monthStart, now).toDouble() /
                ChronoUnit.SECONDS.between(monthStart, monthEnd)
            val projected = if (elapsed >= 2.0 / YearMonth.from(now).lengthOfMonth()) {
                month.first / elapsed
            } else {
                null
            }
            val snapshot = UsageSnapshot(
                login = login,
                monthKey = monthKey,
                allowance = allowance,
                used = month.first,
                billed = month.second,
                today = days[now.toLocalDate().toString()]?.credits ?: 0.0,
                projected = projected,
                percent = ((month.first / allowance) * 100).roundToInt(),
                daysRemaining = ChronoUnit.DAYS.between(now.toLocalDate(), monthEnd.toLocalDate()).toInt(),
                updatedAt = now.toEpochSecond(),
                days = days.values.filter { it.date >= start.toString() }.sortedBy { it.date },
            )
            saveSnapshot(snapshot)
            snapshot
        }

    fun snapshot(): UsageSnapshot? {
        val raw = preferences.getString("snapshot", null) ?: return null
        return runCatching {
            val json = JSONObject(raw)
            val days = json.getJSONArray("days")
            UsageSnapshot(
                login = json.getString("login"),
                monthKey = json.getString("monthKey"),
                allowance = json.getDouble("allowance"),
                used = json.getDouble("used"),
                billed = json.getDouble("billed"),
                today = json.getDouble("today"),
                projected = if (json.isNull("projected")) null else json.getDouble("projected"),
                percent = json.getInt("percent"),
                daysRemaining = json.getInt("daysRemaining"),
                updatedAt = json.getLong("updatedAt"),
                days = (0 until days.length()).map { parseCachedDay(days.getJSONObject(it)) },
            )
        }.getOrNull()
    }

    private fun saveSnapshot(snapshot: UsageSnapshot) {
        val json = JSONObject()
            .put("login", snapshot.login)
            .put("monthKey", snapshot.monthKey)
            .put("allowance", snapshot.allowance)
            .put("used", snapshot.used)
            .put("billed", snapshot.billed)
            .put("today", snapshot.today)
            .put("projected", snapshot.projected)
            .put("percent", snapshot.percent)
            .put("daysRemaining", snapshot.daysRemaining)
            .put("updatedAt", snapshot.updatedAt)
            .put("days", JSONArray(snapshot.days.map { day ->
                JSONObject()
                    .put("date", day.date)
                    .put("credits", day.credits)
                    .put("fetchedAt", day.fetchedAt)
                    .put("models", JSONObject(day.models))
            }))
        preferences.edit().putString("snapshot", json.toString()).apply()
    }

    private fun loadDays(login: String): MutableMap<String, DayUsage> {
        val raw = preferences.getString("days_$login", null) ?: return mutableMapOf()
        return runCatching {
            val array = JSONArray(raw)
            (0 until array.length()).associate { parseCachedDay(array.getJSONObject(it)).let { day -> day.date to day } }
                .toMutableMap()
        }.getOrDefault(mutableMapOf())
    }

    private fun saveDays(login: String, days: Map<String, DayUsage>) {
        val array = JSONArray(days.values.map { day ->
            JSONObject()
                .put("date", day.date)
                .put("credits", day.credits)
                .put("fetchedAt", day.fetchedAt)
                .put("models", JSONObject(day.models))
        })
        preferences.edit().putString("days_$login", array.toString()).apply()
    }

    private fun parseCachedDay(json: JSONObject): DayUsage {
        val modelsJson = json.optJSONObject("models") ?: JSONObject()
        return DayUsage(
            date = json.getString("date"),
            credits = json.getDouble("credits"),
            fetchedAt = json.getLong("fetchedAt"),
            models = modelsJson.keys().asSequence().associateWith { modelsJson.getDouble(it) },
        )
    }

    private fun parseDay(date: String, json: JSONObject, fetchedAt: Long): DayUsage {
        val parsed = parseUsage(json)
        return DayUsage(date, parsed.first, fetchedAt, parsed.third)
    }

    private fun parseUsage(json: JSONObject): Triple<Double, Double, Map<String, Double>> {
        val items = json.optJSONArray("usageItems") ?: JSONArray()
        var credits = 0.0
        var billed = 0.0
        val models = mutableMapOf<String, Double>()
        repeat(items.length()) {
            val item = items.getJSONObject(it)
            val gross = item.optDouble("grossQuantity", 0.0)
            val model = item.optString("model").ifBlank { "Other" }
            credits += gross
            billed += item.optDouble("netAmount", 0.0)
            models[model] = (models[model] ?: 0.0) + gross
        }
        return Triple(credits, billed, models)
    }

    private fun request(token: String, path: String): JSONObject {
        val connection = URL(API_ROOT + path).openConnection() as HttpURLConnection
        connection.connectTimeout = 30_000
        connection.readTimeout = 30_000
        connection.setRequestProperty("Authorization", "Bearer $token")
        connection.setRequestProperty("Accept", "application/vnd.github+json")
        connection.setRequestProperty("X-GitHub-Api-Version", "2026-03-10")
        connection.setRequestProperty("User-Agent", "copilot-usage-android")
        return try {
            val responseCode = connection.responseCode
            if (responseCode !in 200..299) {
                throw errorFor(responseCode, connection.getHeaderField("X-RateLimit-Remaining"))
            }
            connection.inputStream.bufferedReader().use { JSONObject(it.readText()) }
        } finally {
            connection.disconnect()
        }
    }

    private fun errorFor(status: Int, rateRemaining: String?): IllegalStateException {
        val message = when {
            status == 401 -> "GitHub rejected the token. Replace it in Settings."
            status == 429 || status == 403 && rateRemaining == "0" -> "GitHub's API rate limit was reached. Try later."
            status == 403 || status == 404 -> "The token needs read-only Plan account permission."
            status >= 500 -> "GitHub's billing service is unavailable (error $status)."
            else -> "GitHub returned error $status."
        }
        return IllegalStateException(message)
    }

    private companion object {
        const val API_ROOT = "https://api.github.com"
    }
}
