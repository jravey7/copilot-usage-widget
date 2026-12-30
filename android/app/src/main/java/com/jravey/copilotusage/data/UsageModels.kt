package com.jravey.copilotusage.data

data class DayUsage(
    val date: String,
    val credits: Double,
    val fetchedAt: Long,
    val models: Map<String, Double>,
)

data class UsageSnapshot(
    val login: String,
    val monthKey: String,
    val allowance: Double,
    val used: Double,
    val billed: Double,
    val today: Double,
    val projected: Double?,
    val percent: Int,
    val daysRemaining: Int,
    val updatedAt: Long,
    val days: List<DayUsage>,
) {
    val modelTotals: List<Pair<String, Double>>
        get() = days.flatMap { it.models.entries }
            .groupBy { it.key }
            .map { (name, values) -> name to values.sumOf { it.value } }
            .sortedByDescending { it.second }
}
