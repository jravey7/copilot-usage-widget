Set-StrictMode -Version 2.0

$script:ApiRoot = 'https://api.github.com'
$script:CacheVersion = 1
$script:HistoryDays = 30
# Usage can be reported late, so a day is re-fetched until this long after it ends.
$script:SettleHours = 48

function ConvertTo-UnixTime([datetime]$Utc) {
    [long][Math]::Floor(($Utc - [datetime]'1970-01-01').TotalSeconds)
}

function ConvertTo-DayKey([datetime]$Date) {
    $Date.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
}

function Write-JsonFile([string]$Path, $Value) {
    $temp = "$Path.$PID.tmp"
    [IO.File]::WriteAllText($temp, (ConvertTo-Json $Value -Depth 6), (New-Object Text.UTF8Encoding $false))
    Move-Item -LiteralPath $temp -Destination $Path -Force
}

function Read-JsonFile([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try { [IO.File]::ReadAllText($Path) | ConvertFrom-Json } catch { $null }
}

function Get-WidgetSettings([string]$DataDir) {
    $settings = @{ allowance = 7000; refreshSeconds = 30; alwaysOnTop = $true; range = '30D'; collapsed = $false; left = $null; top = $null }
    $saved = Read-JsonFile (Join-Path $DataDir 'settings.json')
    if ($saved) {
        foreach ($property in $saved.PSObject.Properties) {
            if ($settings.ContainsKey($property.Name)) { $settings[$property.Name] = $property.Value }
        }
    }
    $settings
}

function Save-WidgetSettings([string]$DataDir, [hashtable]$Settings) {
    Write-JsonFile (Join-Path $DataDir 'settings.json') $Settings
}

function Save-Token([string]$DataDir, [Security.SecureString]$Token) {
    ConvertFrom-SecureString $Token | Set-Content -LiteralPath (Join-Path $DataDir 'token.dat') -Encoding ASCII
}

function Get-Token([string]$DataDir) {
    $path = Join-Path $DataDir 'token.dat'
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try {
        $secure = (Get-Content -LiteralPath $path -Raw).Trim() | ConvertTo-SecureString -ErrorAction Stop
        (New-Object Net.NetworkCredential '', $secure).Password
    } catch { $null }
}

function Get-ApiErrorMessage([int]$Status, [string]$RateRemaining) {
    if ($Status -eq 401) { return 'GitHub rejected the token. It may be wrong or expired. Open settings to replace it.' }
    if ($Status -eq 429 -or ($Status -eq 403 -and $RateRemaining -eq '0')) { return 'GitHub rate limit reached. The widget will try again at the next refresh.' }
    if ($Status -eq 403 -or $Status -eq 404) { return 'This token cannot read your Copilot usage. It needs the Plan account permission (read-only).' }
    if ($Status -ge 500) { return "GitHub's billing service is unavailable (error $Status). The widget will try again at the next refresh." }
    if ($Status -gt 0) { return "GitHub returned an unexpected error ($Status)." }
    'Could not reach GitHub. Check your connection.'
}

function Invoke-GitHubApi([string]$Token, [string]$Path) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $headers = @{
        Authorization          = "Bearer $Token"
        Accept                 = 'application/vnd.github+json'
        'X-GitHub-Api-Version' = '2026-03-10'
    }
    try {
        Invoke-RestMethod -Uri ($script:ApiRoot + $Path) -Headers $headers -UserAgent 'copilot-usage-widget' -TimeoutSec 30 -UseBasicParsing
    } catch {
        $status = 0
        $remaining = ''
        $response = $null
        if ($_.Exception -is [Net.WebException]) { $response = $_.Exception.Response }
        if ($response) {
            $status = [int]$response.StatusCode
            $remaining = [string]$response.Headers['X-RateLimit-Remaining']
        }
        throw (Get-ApiErrorMessage $status $remaining)
    }
}

function ConvertTo-UsageRecord($Response, [datetime]$NowUtc) {
    $models = @{}
    $gross = 0.0
    $billed = 0.0
    foreach ($item in @($Response.usageItems)) {
        if ($null -eq $item) { continue }
        $gross += [double]$item.grossQuantity
        $billed += [double]$item.netAmount
        $name = [string]$item.model
        if (-not $name) { $name = 'Other' }
        if (-not $models.ContainsKey($name)) { $models[$name] = 0.0 }
        $models[$name] += [double]$item.grossQuantity
    }
    @{ fetchedAt = (ConvertTo-UnixTime $NowUtc); credits = $gross; billed = $billed; models = $models }
}

function New-UsageCache([string]$Login) {
    @{ version = $script:CacheVersion; login = $Login; updatedAt = 0; month = $null; days = @{} }
}

function ConvertFrom-SavedRecord($Saved) {
    $models = @{}
    foreach ($property in $Saved.models.PSObject.Properties) { $models[$property.Name] = [double]$property.Value }
    @{ fetchedAt = [long]$Saved.fetchedAt; credits = [double]$Saved.credits; billed = [double]$Saved.billed; models = $models }
}

function Get-UsageCache([string]$DataDir) {
    $saved = Read-JsonFile (Join-Path $DataDir 'usage-cache.json')
    if (-not $saved) { return $null }
    try {
        if ($saved.version -ne $script:CacheVersion) { return $null }
        $cache = New-UsageCache $saved.login
        $cache.updatedAt = [long]$saved.updatedAt
        if ($saved.month) {
            $cache.month = ConvertFrom-SavedRecord $saved.month
            $cache.month.key = [string]$saved.month.key
        }
        foreach ($property in $saved.days.PSObject.Properties) { $cache.days[$property.Name] = ConvertFrom-SavedRecord $property.Value }
        $cache
    } catch { $null }
}

function Get-DaysToFetch($Cache, [datetime]$NowUtc) {
    $today = $NowUtc.Date
    $first = $today.AddDays(1 - $script:HistoryDays)
    $monthStart = $today.AddDays(1 - $today.Day)
    if ($monthStart -lt $first) { $first = $monthStart }
    for ($day = $today; $day -ge $first; $day = $day.AddDays(-1)) {
        $record = $Cache.days[(ConvertTo-DayKey $day)]
        $settledAt = ConvertTo-UnixTime $day.AddDays(1).AddHours($script:SettleHours)
        if (-not $record -or $record.fetchedAt -lt $settledAt) { $day }
    }
}

function Update-UsageCache {
    param(
        [string]$DataDir,
        [string]$Token,
        [datetime]$NowUtc = [datetime]::UtcNow,
        [hashtable]$Progress = @{},
        [scriptblock]$Fetch = { param($Path) Invoke-GitHubApi $Token $Path }
    )
    $login = [string](& $Fetch '/user').login
    $cache = Get-UsageCache $DataDir
    if (-not $cache -or $cache.login -ne $login) { $cache = New-UsageCache $login }

    $base = "/users/$login/settings/billing/ai_credit/usage"
    $month = ConvertTo-UsageRecord (& $Fetch "${base}?year=$($NowUtc.Year)&month=$($NowUtc.Month)") $NowUtc
    $month.key = $NowUtc.ToString('yyyy-MM')
    $cache.month = $month

    $days = @(Get-DaysToFetch $cache $NowUtc)
    $Progress.total = $days.Count
    $path = Join-Path $DataDir 'usage-cache.json'
    try {
        for ($i = 0; $i -lt $days.Count; $i++) {
            $Progress.done = $i
            $day = $days[$i]
            $cache.days[(ConvertTo-DayKey $day)] = ConvertTo-UsageRecord (& $Fetch "${base}?year=$($day.Year)&month=$($day.Month)&day=$($day.Day)") $NowUtc
        }
        $cache.updatedAt = ConvertTo-UnixTime $NowUtc
    } finally {
        # Keep the days already downloaded so an interrupted first load can resume.
        Write-JsonFile $path $cache
    }
    $cache
}

function Get-UsageSummary($Cache, [double]$Allowance, [datetime]$NowUtc) {
    $monthStart = $NowUtc.Date.AddDays(1 - $NowUtc.Day)
    $monthEnd = $monthStart.AddMonths(1)
    $elapsed = ($NowUtc - $monthStart).TotalDays / ($monthEnd - $monthStart).TotalDays
    $used = 0.0
    $billed = 0.0
    if ($Cache.month -and $Cache.month.key -eq $NowUtc.ToString('yyyy-MM')) {
        $used = $Cache.month.credits
        $billed = $Cache.month.billed
    }
    $today = $Cache.days[(ConvertTo-DayKey $NowUtc)]
    $projected = $null
    # A projection from the first day or two swings too much to be useful.
    if (($NowUtc - $monthStart).TotalDays -ge 2) { $projected = $used / $elapsed }
    @{
        used      = $used
        billed    = $billed
        fraction  = $used / $Allowance
        elapsed   = $elapsed
        projected = $projected
        today     = $(if ($today) { $today.credits } else { 0.0 })
        resetsIn  = $monthEnd - $NowUtc
    }
}

function Get-UsageSeries($Cache, [string]$Range, [datetime]$NowUtc) {
    $today = $NowUtc.Date
    $start = switch ($Range) {
        '7D' { $today.AddDays(-6) }
        '30D' { $today.AddDays(-29) }
        default { $today.AddDays(1 - $today.Day) }
    }
    $running = 0.0
    for ($day = $start; $day -le $today; $day = $day.AddDays(1)) {
        $record = $Cache.days[(ConvertTo-DayKey $day)]
        $credits = 0.0
        $models = @{}
        if ($record) { $credits = $record.credits; $models = $record.models }
        $running += $credits
        [pscustomobject]@{ date = $day; credits = $credits; cumulative = $running; models = $models; hasData = [bool]$record }
    }
}

function Get-ModelTotals($Series) {
    $totals = @{}
    foreach ($point in @($Series)) {
        foreach ($name in $point.models.Keys) {
            if (-not $totals.ContainsKey($name)) { $totals[$name] = 0.0 }
            $totals[$name] += $point.models[$name]
        }
    }
    $totals.GetEnumerator() | Where-Object { $_.Value -gt 0 } | Sort-Object Value -Descending |
        ForEach-Object { [pscustomobject]@{ model = $_.Key; credits = $_.Value } }
}

function New-DemoCache([datetime]$NowUtc) {
    $random = New-Object Random 11
    $cache = New-UsageCache 'demo'
    $cache.updatedAt = ConvertTo-UnixTime $NowUtc
    $monthTotal = 0.0
    for ($i = 30; $i -ge 0; $i--) {
        $day = $NowUtc.Date.AddDays(-$i)
        $scale = 1.0
        if ($day.DayOfWeek -eq 'Saturday' -or $day.DayOfWeek -eq 'Sunday') { $scale = 0.25 }
        $models = @{
            'Model A' = [Math]::Round($random.Next(60, 260) * $scale, 1)
            'Model B' = [Math]::Round($random.Next(10, 130) * $scale, 1)
            'Model C' = [Math]::Round($random.Next(0, 40) * $scale, 1)
        }
        $credits = ($models.Values | Measure-Object -Sum).Sum
        $cache.days[(ConvertTo-DayKey $day)] = @{ fetchedAt = $cache.updatedAt; credits = $credits; billed = 0.0; models = $models }
        if ($day.Month -eq $NowUtc.Month) { $monthTotal += $credits }
    }
    $cache.month = @{ key = $NowUtc.ToString('yyyy-MM'); fetchedAt = $cache.updatedAt; credits = $monthTotal; billed = 0.0; models = @{} }
    $cache
}

Export-ModuleMember -Function Get-WidgetSettings, Save-WidgetSettings, Save-Token, Get-Token, Get-ApiErrorMessage,
    Get-UsageCache, Update-UsageCache, Get-UsageSummary, Get-UsageSeries, Get-ModelTotals, New-DemoCache
