package com.jravey.copilotusage

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.jravey.copilotusage.data.UsageRepository
import com.jravey.copilotusage.data.UsageSnapshot
import com.jravey.copilotusage.widget.UsageWidgetProvider
import kotlinx.coroutines.launch
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import kotlin.math.max
import kotlin.math.min

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        UsageWidgetProvider.schedulePeriodicRefresh(this)
        val repository = UsageRepository(this)
        setContent {
            MaterialTheme(colorScheme = darkColorScheme) {
                Surface(color = Background) {
                    CopilotUsageApp(
                        repository = repository,
                        openTokenPage = {
                            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(TOKEN_URL)))
                        },
                        openSubscriptionPage = {
                            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(COPILOT_SETTINGS_URL)))
                        },
                    )
                }
            }
        }
    }

    private companion object {
        const val TOKEN_URL =
            "https://github.com/settings/personal-access-tokens/new?name=Copilot+usage+Android&description=Reads+Copilot+usage+for+the+Android+app&expires_in=90&plan=read"
        const val COPILOT_SETTINGS_URL = "https://github.com/settings/copilot"
    }
}

private val Background = Color(0xFF181C21)
private val Surface = Color(0xFF222830)
private val Accent = Color(0xFF4CB5A8)
private val Warning = Color(0xFFE3A94B)
private val Danger = Color(0xFFF0736A)
private val Text = Color(0xFFE6EAEE)
private val Muted = Color(0xFF9BA6B2)
private val Line = Color(0xFF343D47)

private val darkColorScheme = androidx.compose.material3.darkColorScheme(
    background = Background,
    surface = Surface,
    primary = Accent,
    onPrimary = Background,
    onBackground = Text,
    onSurface = Text,
    error = Danger,
)

@Composable
private fun CopilotUsageApp(
    repository: UsageRepository,
    openTokenPage: () -> Unit,
    openSubscriptionPage: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var snapshot by remember { mutableStateOf(repository.snapshot()) }
    var settingsOpen by remember { mutableStateOf(!repository.hasToken()) }
    var refreshing by remember { mutableStateOf(false) }
    var progress by remember { mutableStateOf(0 to 0) }
    var error by remember { mutableStateOf<String?>(null) }

    fun refresh() {
        if (refreshing) return
        refreshing = true
        error = null
        scope.launch {
            runCatching {
                repository.refresh { done, total -> progress = done to total }
            }.onSuccess {
                snapshot = it
                UsageWidgetProvider.updateAll(context)
            }.onFailure {
                error = it.message ?: "Could not refresh usage."
            }
            refreshing = false
        }
    }

    LaunchedEffect(Unit) {
        if (repository.hasToken()) refresh()
    }

    Scaffold(
        containerColor = Background,
        topBar = {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .safeDrawingPadding()
                    .padding(horizontal = 20.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("Copilot Usage", fontWeight = FontWeight.Bold, fontSize = 19.sp)
                Spacer(Modifier.weight(1f))
                TextButton(onClick = { settingsOpen = true }) {
                    Text("Settings", color = Accent)
                }
            }
        },
    ) { padding ->
        Box(
            Modifier
                .fillMaxSize()
                .padding(padding),
        ) {
            if (settingsOpen) {
                SettingsScreen(
                    allowance = repository.allowance(),
                    openTokenPage = openTokenPage,
                    openSubscriptionPage = openSubscriptionPage,
                    hasToken = repository.hasToken(),
                    onCancel = { if (repository.hasToken()) settingsOpen = false },
                    onSave = { token, allowance ->
                        repository.setConfiguration(token, allowance)
                        settingsOpen = false
                        refresh()
                    },
                    onRemoveToken = {
                        repository.clearToken()
                        snapshot = null
                        settingsOpen = true
                    },
                )
            } else {
                Dashboard(
                    snapshot = snapshot,
                    refreshing = refreshing,
                    progress = progress,
                    error = error,
                    onRefresh = ::refresh,
                )
            }
        }
    }
}

@Composable
private fun SettingsScreen(
    allowance: Double,
    openTokenPage: () -> Unit,
    openSubscriptionPage: () -> Unit,
    hasToken: Boolean,
    onCancel: () -> Unit,
    onSave: (String?, Double) -> Unit,
    onRemoveToken: () -> Unit,
) {
    var token by remember { mutableStateOf("") }
    var allowanceText by remember(allowance) { mutableStateOf(allowance.toInt().toString()) }
    val parsedAllowance = allowanceText.toDoubleOrNull()
    val canSave = (hasToken || token.isNotBlank()) && parsedAllowance != null && parsedAllowance > 0

    Column(
        Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(20.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Text("Settings", fontSize = 28.sp, fontWeight = FontWeight.Bold)
        Text(
            "Create a fine-grained token with read-only Plan access. The encrypted token stays on this phone and is only sent to GitHub.",
            color = Muted,
        )
        OutlinedButton(onClick = openTokenPage, modifier = Modifier.fillMaxWidth()) {
            Text(if (hasToken) "Create a replacement token" else "Create token on GitHub")
        }
        OutlinedButton(onClick = openSubscriptionPage, modifier = Modifier.fillMaxWidth()) {
            Text("Manage GitHub Copilot subscription")
        }
        OutlinedTextField(
            value = token,
            onValueChange = { token = it },
            label = { Text(if (hasToken) "Replacement token (optional)" else "GitHub token") },
            visualTransformation = PasswordVisualTransformation(),
            singleLine = true,
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
            modifier = Modifier.fillMaxWidth(),
        )
        Text("Plan allowance", fontWeight = FontWeight.SemiBold)
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            PlanButton("Pro", 1500.0) { allowanceText = "1500" }
            PlanButton("Pro+", 7000.0) { allowanceText = "7000" }
            PlanButton("Max", 20000.0) { allowanceText = "20000" }
        }
        OutlinedTextField(
            value = allowanceText,
            onValueChange = { allowanceText = it.filter(Char::isDigit) },
            label = { Text("Credits per month") },
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
        )
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            if (hasToken) OutlinedButton(onClick = onCancel, Modifier.weight(1f)) { Text("Cancel") }
            Button(
                onClick = { onSave(token.ifBlank { null }, parsedAllowance ?: 0.0) },
                enabled = canSave,
                modifier = Modifier.weight(1f),
            ) { Text("Save") }
        }
        if (hasToken) {
            HorizontalDivider(color = Line)
            TextButton(onClick = onRemoveToken) { Text("Remove token from this phone", color = Danger) }
        }
    }
}

@Composable
private fun PlanButton(label: String, credits: Double, onClick: () -> Unit) {
    OutlinedButton(onClick = onClick) {
        Text(label, maxLines = 1)
    }
}

@Composable
private fun Dashboard(
    snapshot: UsageSnapshot?,
    refreshing: Boolean,
    progress: Pair<Int, Int>,
    error: String?,
    onRefresh: () -> Unit,
) {
    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(20.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        if (error != null) {
            Text(error, color = Warning, modifier = Modifier.fillMaxWidth())
        }
        if (snapshot == null) {
            Text("No usage loaded yet.", fontSize = 24.sp, fontWeight = FontWeight.Bold)
            Text("Refresh to download your usage from GitHub.", color = Muted)
            Button(onClick = onRefresh, enabled = !refreshing) { Text("Refresh") }
            return@Column
        }

        Row(verticalAlignment = Alignment.Bottom) {
            Column(Modifier.weight(1f)) {
                Text("MONTHLY USAGE", color = Muted, fontSize = 12.sp, letterSpacing = 1.sp)
                Text(formatCredits(snapshot.used), fontSize = 44.sp, fontWeight = FontWeight.Bold)
            }
            Button(onClick = onRefresh, enabled = !refreshing) {
                if (refreshing) {
                    CircularProgressIndicator(
                        modifier = Modifier
                            .width(18.dp)
                            .height(18.dp),
                        strokeWidth = 2.dp,
                        color = Background,
                    )
                } else {
                    Text("↻ Refresh")
                }
            }
        }
        val progressColor = when {
            snapshot.used >= snapshot.allowance -> Danger
            snapshot.projected != null && snapshot.projected > snapshot.allowance -> Warning
            else -> Accent
        }
        LinearProgressIndicator(
            progress = { (snapshot.used / snapshot.allowance).toFloat().coerceIn(0f, 1f) },
            modifier = Modifier
                .fillMaxWidth()
                .height(8.dp),
            color = progressColor,
            trackColor = Line,
        )
        Text(
            "${snapshot.percent}% of ${formatCredits(snapshot.allowance)} credits",
            color = Muted,
        )
        if (refreshing && progress.second > 0) {
            Text("Loading history: ${progress.first} of ${progress.second}", color = Muted)
        }

        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.fillMaxWidth()) {
            StatCard("Today", formatCredits(snapshot.today), Modifier.weight(1f))
            StatCard("Projected", snapshot.projected?.let(::formatCredits) ?: "—", Modifier.weight(1f))
            StatCard("Reset", "${snapshot.daysRemaining} days", Modifier.weight(1f))
        }

        Card {
            InteractiveUsageChart(snapshot)
        }

        Card {
            Text("Models", fontWeight = FontWeight.Bold, fontSize = 17.sp)
            snapshot.modelTotals.take(8).forEach { (model, credits) ->
                Row(Modifier.padding(top = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(model, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                    Text("${formatCredits(credits)} credits", color = Muted)
                }
            }
        }
        Text(
            "Updated ${
                DateTimeFormatter.ofPattern("MMM d, h:mm a").withZone(ZoneId.systemDefault())
                    .format(Instant.ofEpochSecond(snapshot.updatedAt))
            } · ${snapshot.login}",
            color = Muted,
            fontSize = 12.sp,
        )
    }
}

@Composable
private fun StatCard(label: String, value: String, modifier: Modifier = Modifier) {
    Card(modifier = modifier) {
        Text(label, color = Muted, fontSize = 12.sp)
        Spacer(Modifier.height(5.dp))
        Text(value, fontSize = 18.sp, fontWeight = FontWeight.Bold)
    }
}

@Composable
private fun Card(modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    Surface(
        modifier = modifier,
        color = Surface,
        shape = RoundedCornerShape(14.dp),
    ) {
        Column(Modifier.padding(16.dp), content = { content() })
    }
}

private enum class ChartRange(val title: String) {
    SevenDays("7D"),
    ThirtyDays("30D"),
    Month("Month"),
    Pace("Pace"),
}

@Composable
private fun InteractiveUsageChart(snapshot: UsageSnapshot) {
    var range by remember { mutableStateOf(ChartRange.ThirtyDays) }
    val days = remember(range, snapshot.updatedAt) {
        when (range) {
            ChartRange.SevenDays -> snapshot.days.takeLast(7)
            ChartRange.ThirtyDays -> snapshot.days.takeLast(30)
            ChartRange.Month -> snapshot.days.filter { it.date.startsWith(snapshot.monthKey) }
            ChartRange.Pace -> snapshot.days.filter { it.date.startsWith(snapshot.monthKey) }
        }
    }
    var selectedIndex by remember(range, snapshot.updatedAt) { mutableStateOf<Int?>(null) }
    val selected = selectedIndex?.let(days::getOrNull)

    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        ChartRange.entries.forEach { item ->
            TextButton(
                onClick = {
                    range = item
                    selectedIndex = null
                },
                modifier = Modifier.weight(1f),
                colors = ButtonDefaults.textButtonColors(
                    containerColor = if (range == item) Line else Color.Transparent,
                    contentColor = if (range == item) Text else Muted,
                ),
            ) {
                Text(item.title, maxLines = 1, fontSize = 12.sp)
            }
        }
    }
    Spacer(Modifier.height(4.dp))
    UsageChart(
        snapshot = snapshot,
        days = days,
        pace = range == ChartRange.Pace,
        selectedIndex = selectedIndex,
        onSelect = { selectedIndex = it },
    )
    Spacer(Modifier.height(8.dp))
    Row {
        Text(
            days.firstOrNull()?.date?.let(::formatDate) ?: "No data",
            color = Muted,
            fontSize = 12.sp,
        )
        Spacer(Modifier.weight(1f))
        Text(days.lastOrNull()?.date?.let(::formatDate) ?: "", color = Muted, fontSize = 12.sp)
    }
    Spacer(Modifier.height(10.dp))
    HorizontalDivider(color = Line)
    Spacer(Modifier.height(10.dp))
    if (selected == null) {
        Text("Tap a day to inspect its usage", color = Muted, fontSize = 13.sp)
    } else {
        Row(verticalAlignment = Alignment.Bottom) {
            Column(Modifier.weight(1f)) {
                Text(formatDate(selected.date), fontWeight = FontWeight.SemiBold)
                Text("Daily usage", color = Muted, fontSize = 12.sp)
            }
            Text(
                "${formatCredits(selected.credits)} credits",
                color = Accent,
                fontWeight = FontWeight.Bold,
            )
        }
        selected.models.toList()
            .sortedByDescending { it.second }
            .take(4)
            .forEach { (model, credits) ->
                Row(Modifier.padding(top = 6.dp)) {
                    Text(
                        model,
                        modifier = Modifier.weight(1f),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        color = Muted,
                        fontSize = 12.sp,
                    )
                    Text(formatCredits(credits), color = Muted, fontSize = 12.sp)
                }
            }
    }
}

@Composable
private fun UsageChart(
    snapshot: UsageSnapshot,
    days: List<com.jravey.copilotusage.data.DayUsage>,
    pace: Boolean,
    selectedIndex: Int?,
    onSelect: (Int) -> Unit,
) {
    val cumulative = remember(days) { days.runningFold(0.0) { total, day -> total + day.credits }.drop(1) }
    val values = if (pace) cumulative else days.map { it.credits }
    val maxValue = max(values.maxOrNull() ?: 1.0, 1.0)
    Canvas(
        Modifier
            .fillMaxWidth()
            .height(170.dp)
            .pointerInput(days) {
                detectTapGestures { offset ->
                    if (days.isNotEmpty()) {
                        val widthPerDay = size.width / days.size.toFloat()
                        onSelect((offset.x / widthPerDay).toInt().coerceIn(0, days.lastIndex))
                    }
                }
            },
    ) {
        if (days.isEmpty()) return@Canvas
        val chartTop = 8.dp.toPx()
        val chartBottom = size.height - 2.dp.toPx()
        val chartHeight = chartBottom - chartTop
        val slot = size.width / days.size
        drawLine(
            color = Line,
            start = Offset(0f, chartBottom),
            end = Offset(size.width, chartBottom),
            strokeWidth = 1.dp.toPx(),
        )

        if (pace) {
            val path = Path()
            values.forEachIndexed { index, value ->
                val x = slot * (index + 0.5f)
                val y = chartBottom - (value / maxValue).toFloat() * chartHeight
                if (index == 0) path.moveTo(x, y) else path.lineTo(x, y)
            }
            val monthLength = LocalDate.parse("${snapshot.monthKey}-01").lengthOfMonth().toFloat()
            drawLine(
                color = Muted,
                start = Offset(slot * 0.5f, chartBottom),
                end = Offset(
                    slot * (values.lastIndex + 0.5f),
                    chartBottom - (snapshot.allowance / maxValue).toFloat() * chartHeight,
                ),
                strokeWidth = 1.5.dp.toPx(),
                cap = StrokeCap.Round,
            )
            drawPath(path, Accent, style = Stroke(width = 3.dp.toPx(), cap = StrokeCap.Round))
        } else {
            days.forEachIndexed { index, day ->
                val x = slot * index + slot * 0.18f
                val barWidth = slot * 0.64f
                val barHeight = max((day.credits / maxValue).toFloat() * chartHeight, 2.dp.toPx())
                drawRect(
                    color = if (selectedIndex == index) Warning else Accent.copy(alpha = 0.78f),
                    topLeft = Offset(x, chartBottom - barHeight),
                    size = androidx.compose.ui.geometry.Size(barWidth, barHeight),
                )
            }
        }

        selectedIndex?.let { index ->
            if (index in days.indices) {
                val x = slot * (index + 0.5f)
                drawLine(
                    color = Text,
                    start = Offset(x, chartTop),
                    end = Offset(x, chartBottom),
                    strokeWidth = 1.dp.toPx(),
                )
                drawCircle(
                    color = Warning,
                    radius = 4.dp.toPx(),
                    center = Offset(
                        x,
                        chartBottom - (values[index] / maxValue).toFloat() * chartHeight,
                    ),
                )
            }
        }
    }
}

private fun formatDate(date: String) =
    LocalDate.parse(date).format(DateTimeFormatter.ofPattern("MMM d"))

private fun formatCredits(value: Double): String =
    if (value > 0 && value < 10) String.format("%.1f", value) else String.format("%,.0f", value)
