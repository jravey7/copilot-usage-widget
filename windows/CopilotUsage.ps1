param(
    [string]$DataDir = (Join-Path $env:LOCALAPPDATA 'CopilotUsageWidget'),
    # Shows made-up data without contacting GitHub or saving anything.
    [switch]$Demo
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

$modulePath = Join-Path $PSScriptRoot 'UsageData.psm1'
Import-Module $modulePath -Force
$null = New-Item -ItemType Directory -Force -Path $DataDir

if (-not $Demo) {
    $isFirst = $false
    $mutex = New-Object Threading.Mutex $true, 'Local\CopilotUsageWidget', ([ref]$isFirst)
    if (-not $isFirst) { exit }
}

$tokenUrl = 'https://github.com/settings/personal-access-tokens/new?name=Copilot+usage+widget&description=Reads+Copilot+usage+for+the+desktop+widget&expires_in=90&plan=read'
$manageCopilotUrl = 'https://github.com/settings/copilot'

$window = [Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Widget.xaml')))
$ui = @{}
foreach ($name in 'Root', 'RefreshButton', 'PinButton', 'CollapseButton', 'SettingsButton', 'CloseButton', 'TitleText', 'UsagePanel', 'PercentText', 'UsedText',
    'AllowanceText', 'Meter', 'MeterTrack', 'MeterFill', 'MeterPace', 'DetailPanel', 'TodayText', 'ProjectedText', 'ResetText', 'Range7D', 'Range30D',
    'RangeMonth', 'RangePace', 'ChartFrame', 'Chart', 'AxisStart', 'AxisEnd', 'ReadoutLabel', 'ReadoutValue', 'ModelRows', 'SettingsPanel', 'TokenHelp',
    'CreateTokenButton', 'ManageCopilotButton', 'TokenBox', 'PlanPro', 'PlanProPlus', 'PlanMax', 'PlanCustom', 'AllowanceBox', 'RefreshBox', 'CancelButton', 'SaveButton', 'StatusText') {
    $ui[$name] = $window.FindName($name)
}
$rangeButtons = @($ui.Range7D, $ui.Range30D, $ui.RangeMonth, $ui.RangePace)
$planButtons = @($ui.PlanPro, $ui.PlanProPlus, $ui.PlanMax, $ui.PlanCustom)

function New-Brush([string]$Color) {
    $brush = New-Object Windows.Media.SolidColorBrush ([Windows.Media.ColorConverter]::ConvertFromString($Color))
    $brush.Freeze()
    $brush
}
$brushes = @{
    Text = New-Brush '#E6EAEE'; Muted = New-Brush '#9BA6B2'; Line = New-Brush '#2D343C'
    Ok = New-Brush '#4CB5A8'; OkBright = New-Brush '#9BE3D9'; OkFaint = New-Brush '#334CB5A8'
    Warn = New-Brush '#E3A94B'; Over = New-Brush '#F0736A'; Clear = New-Brush '#00000000'
}

$state = @{
    settings = Get-WidgetSettings $DataDir
    cache = $null; series = @(); bars = @(); marker = $null
    hover = -1; pinned = -1; slot = 0.0
    worker = $null; failures = 0; retryAt = [datetime]::MinValue; error = $null; inSettings = $false
}

function Format-Credits([double]$Value) {
    if ($Value -gt 0 -and $Value -lt 10) { return $Value.ToString('0.0') }
    $Value.ToString('N0')
}

function Format-Span([timespan]$Span) {
    if ($Span.TotalDays -ge 1) { return '{0}d {1}h' -f [int][Math]::Floor($Span.TotalDays), $Span.Hours }
    if ($Span.TotalHours -ge 1) { return '{0}h {1}m' -f $Span.Hours, $Span.Minutes }
    '{0}m' -f [Math]::Max(1, $Span.Minutes)
}

function Save-State {
    if ($Demo) { return }
    if ($window.WindowState -eq 'Normal') {
        $state.settings.left = $window.Left
        $state.settings.top = $window.Top
    }
    Save-WidgetSettings $DataDir $state.settings
}

function Limit-WindowPosition {
    $left = [Windows.SystemParameters]::VirtualScreenLeft
    $top = [Windows.SystemParameters]::VirtualScreenTop
    $right = $left + [Windows.SystemParameters]::VirtualScreenWidth
    $bottom = $top + [Windows.SystemParameters]::VirtualScreenHeight
    $window.Left = [Math]::Max($left, [Math]::Min($window.Left, $right - $window.ActualWidth))
    $window.Top = [Math]::Max($top, [Math]::Min($window.Top, $bottom - $window.ActualHeight))
}

function Update-Status {
    $ui.StatusText.Foreground = $brushes.Muted
    if ($state.error) {
        $ui.StatusText.Foreground = $brushes.Warn
        $ui.StatusText.Text = $state.error
    } elseif ($state.inSettings) {
        $ui.StatusText.Text = ''
    } elseif ($Demo) {
        $ui.StatusText.Text = 'Demo data, not your real usage'
    } elseif ($state.worker -and (-not $state.worker.quiet -or $state.worker.progress.total -gt 5)) {
        $progress = $state.worker.progress
        $ui.StatusText.Text = 'Updating...'
        if ($progress.total -gt 5) { $ui.StatusText.Text = 'Loading history: day {0} of {1}' -f ($progress.done + 1), $progress.total }
    } elseif ($state.cache -and $state.cache.updatedAt) {
        $age = [datetime]::UtcNow - ([datetime]'1970-01-01').AddSeconds($state.cache.updatedAt)
        $ui.StatusText.Text = 'Updated just now'
        if ($age.TotalMinutes -ge 1) { $ui.StatusText.Text = 'Updated {0} ago' -f (Format-Span $age) }
    } else {
        $ui.StatusText.Text = ''
    }
    $ui.StatusText.Visibility = 'Visible'
    if (-not $ui.StatusText.Text) { $ui.StatusText.Visibility = 'Collapsed' }
}

function Update-Summary {
    $allowance = [double]$state.settings.allowance
    $ui.AllowanceText.Text = 'of {0:N0} credits' -f $allowance
    $width = $ui.Meter.ActualWidth
    $ui.MeterTrack.Width = $width
    if (-not $state.cache) {
        $ui.MeterFill.Width = 0
        $ui.MeterPace.Visibility = 'Hidden'
        return
    }
    $summary = Get-UsageSummary $state.cache $allowance ([datetime]::UtcNow)
    $brush = $brushes.Ok
    if ($null -ne $summary.projected -and $summary.projected -gt $allowance) { $brush = $brushes.Warn }
    if ($summary.used -ge $allowance) { $brush = $brushes.Over }

    $ui.UsedText.Text = Format-Credits $summary.used
    $ui.PercentText.Text = '{0:0}%' -f ($summary.fraction * 100)
    $ui.PercentText.Foreground = $brush
    $ui.MeterFill.Fill = $brush
    # The 1.0 matters: with an integer 1, PowerShell picks the integer overload and rounds the fraction.
    $ui.MeterFill.Width = $width * [Math]::Min(1.0, $summary.fraction)
    $ui.MeterPace.Visibility = 'Visible'
    [Windows.Controls.Canvas]::SetLeft($ui.MeterPace, [Math]::Min($width - 2, $width * $summary.elapsed))

    $ui.TodayText.Text = Format-Credits $summary.today
    $ui.ResetText.Text = Format-Span $summary.resetsIn
    $ui.ProjectedText.Text = 'After day 2'
    $ui.ProjectedText.Foreground = $brushes.Text
    if ($null -ne $summary.projected) {
        $ui.ProjectedText.Text = Format-Credits $summary.projected
        if ($summary.projected -gt $allowance) {
            $ui.ProjectedText.Text += ' (over)'
            $ui.ProjectedText.Foreground = $brush
        }
    }
    if ($summary.billed -gt 0) { $ui.AllowanceText.Text += ', ${0:N2} extra' -f $summary.billed }
}

function Add-ChartLine([double]$X1, [double]$Y1, [double]$X2, [double]$Y2, $Brush, [bool]$Dashed) {
    $line = New-Object Windows.Shapes.Line
    $line.X1 = $X1; $line.Y1 = $Y1; $line.X2 = $X2; $line.Y2 = $Y2
    $line.Stroke = $Brush
    $line.StrokeThickness = 1
    if ($Dashed) { $line.StrokeDashArray = [Windows.Media.DoubleCollection]::Parse('3 3') }
    $null = $ui.Chart.Children.Add($line)
}

function Add-ChartLabel([string]$Text) {
    $label = New-Object Windows.Controls.TextBlock
    $label.Text = $Text
    $label.FontSize = 10
    $label.Foreground = $brushes.Muted
    $null = $ui.Chart.Children.Add($label)
}

function Update-Chart {
    $ui.Chart.Children.Clear()
    $state.bars = @()
    $state.marker = $null
    $state.series = @()
    $width = $ui.Chart.ActualWidth
    if (-not $state.cache -or $width -le 0) { Update-Readout; return }

    $now = [datetime]::UtcNow
    $range = $state.settings.range
    $series = @(Get-UsageSeries $state.cache $range $now)
    $state.series = $series
    if ($state.pinned -ge $series.Count) { $state.pinned = -1 }
    if ($state.hover -ge $series.Count) { $state.hover = -1 }
    $height = $ui.Chart.Height
    $plotTop = 16.0
    $plotHeight = $height - $plotTop - 1
    $lastDate = $series[-1].date

    if ($range -eq 'Pace') {
        $allowance = [double]$state.settings.allowance
        $dayCount = [datetime]::DaysInMonth($now.Year, $now.Month)
        $state.slot = $width / $dayCount
        $top = [Math]::Max($allowance, $series[-1].cumulative)
        Add-ChartLabel ('{0:N0}' -f $top)
        Add-ChartLine 0 ($height - 1) $width ($plotTop + $plotHeight * (1 - $allowance / $top)) $brushes.Muted $true

        $points = New-Object Windows.Media.PointCollection
        $points.Add((New-Object Windows.Point 0, ($height - 1)))
        for ($i = 0; $i -lt $series.Count; $i++) {
            $points.Add((New-Object Windows.Point (($i + 1) * $state.slot), ($plotTop + $plotHeight * (1 - $series[$i].cumulative / $top))))
        }
        $area = New-Object Windows.Shapes.Polygon
        $area.Points = $points.Clone()
        $area.Points.Add((New-Object Windows.Point ($series.Count * $state.slot), ($height - 1)))
        $area.Fill = $brushes.OkFaint
        $null = $ui.Chart.Children.Add($area)
        $line = New-Object Windows.Shapes.Polyline
        $line.Points = $points
        $line.Stroke = $brushes.Ok
        $line.StrokeThickness = 2
        $line.StrokeLineJoin = 'Round'
        $null = $ui.Chart.Children.Add($line)

        $marker = New-Object Windows.Shapes.Ellipse
        $marker.Width = 8; $marker.Height = 8
        $marker.Fill = $brushes.OkBright
        $marker.Visibility = 'Hidden'
        $null = $ui.Chart.Children.Add($marker)
        $state.marker = @{ shape = $marker; points = $points }
        $lastDate = $series[0].date.AddDays($dayCount - 1)
    } else {
        $state.slot = $width / $series.Count
        $top = [double]($series | Measure-Object credits -Maximum).Maximum
        if ($top -gt 0) { Add-ChartLabel ('{0} peak' -f (Format-Credits $top)) }
        $gap = [Math]::Min(6.0, $state.slot * 0.25)
        $state.bars = @(for ($i = 0; $i -lt $series.Count; $i++) {
                $bar = New-Object Windows.Shapes.Rectangle
                $bar.Width = [Math]::Min(36.0, [Math]::Max(1.0, $state.slot - $gap))
                $bar.Height = 0
                if ($top -gt 0 -and $series[$i].credits -gt 0) { $bar.Height = [Math]::Max(2.0, $plotHeight * $series[$i].credits / $top) }
                $bar.RadiusX = 2; $bar.RadiusY = 2
                [Windows.Controls.Canvas]::SetLeft($bar, $i * $state.slot + ($state.slot - $bar.Width) / 2)
                [Windows.Controls.Canvas]::SetTop($bar, $height - 1 - $bar.Height)
                $null = $ui.Chart.Children.Add($bar)
                $bar
            })
        Add-ChartLine 0 ($height - 0.5) $width ($height - 0.5) $brushes.Line $false
    }
    $ui.AxisStart.Text = $series[0].date.ToString('MMM d')
    $ui.AxisEnd.Text = $lastDate.ToString('MMM d')
    Update-Readout
}

function Update-Readout {
    $selected = $state.hover
    if ($selected -lt 0) { $selected = $state.pinned }
    $series = $state.series
    $ui.ModelRows.Children.Clear()
    $ui.ModelRows.RowDefinitions.Clear()

    for ($i = 0; $i -lt $state.bars.Count; $i++) {
        $state.bars[$i].Fill = $brushes.Ok
        $state.bars[$i].Opacity = 1
        if ($i -eq $selected) { $state.bars[$i].Fill = $brushes.OkBright } elseif ($selected -ge 0) { $state.bars[$i].Opacity = 0.55 }
    }
    if ($state.marker) {
        $state.marker.shape.Visibility = 'Hidden'
        if ($selected -ge 0) {
            $point = $state.marker.points[$selected + 1]
            [Windows.Controls.Canvas]::SetLeft($state.marker.shape, $point.X - 4)
            [Windows.Controls.Canvas]::SetTop($state.marker.shape, $point.Y - 4)
            $state.marker.shape.Visibility = 'Visible'
        }
    }
    if ($series.Count -eq 0) {
        $ui.ReadoutLabel.Text = 'No usage loaded yet'
        $ui.ReadoutValue.Text = ''
        return
    }

    $isPace = $state.settings.range -eq 'Pace'
    if ($selected -ge 0) {
        $point = $series[$selected]
        $ui.ReadoutLabel.Text = $point.date.ToString('ddd, MMM d')
        $ui.ReadoutValue.Text = '{0} credits' -f (Format-Credits $point.credits)
        if ($isPace) { $ui.ReadoutValue.Text = '{0} so far' -f (Format-Credits $point.cumulative) }
        if (-not $point.hasData) { $ui.ReadoutValue.Text = 'Not loaded yet' }
        $scope = @($point)
        if ($isPace) { $scope = $series[0..$selected] }
    } else {
        $average = $series[-1].cumulative / $series.Count
        $ui.ReadoutLabel.Text = switch ($state.settings.range) { '7D' { 'Last 7 days' } '30D' { 'Last 30 days' } default { 'This month' } }
        $ui.ReadoutValue.Text = '{0} credits, {1}/day' -f (Format-Credits $series[-1].cumulative), (Format-Credits $average)
        $scope = $series
    }

    $rows = @(Get-ModelTotals $scope)
    if ($rows.Count -gt 3) {
        $rest = ($rows[2..($rows.Count - 1)] | Measure-Object credits -Sum).Sum
        $rows = @($rows[0], $rows[1], [pscustomobject]@{ model = '{0} other models' -f ($rows.Count - 2); credits = $rest })
    }
    for ($i = 0; $i -lt 3; $i++) {
        $row = New-Object Windows.Controls.RowDefinition
        $row.Height = New-Object Windows.GridLength 18
        $ui.ModelRows.RowDefinitions.Add($row)
        if ($i -ge $rows.Count) { continue }
        $value = New-Object Windows.Controls.TextBlock
        $value.Text = Format-Credits $rows[$i].credits
        $value.HorizontalAlignment = 'Right'
        $label = New-Object Windows.Controls.TextBlock
        $label.Text = $rows[$i].model
        $label.Foreground = $brushes.Muted
        $label.TextTrimming = 'CharacterEllipsis'
        $label.Margin = '0,0,60,0'
        foreach ($cell in $label, $value) {
            [Windows.Controls.Grid]::SetRow($cell, $i)
            $null = $ui.ModelRows.Children.Add($cell)
        }
    }
}

function Update-Display {
    Update-Summary
    Update-Chart
    Update-Status
}

function Set-Collapsed([bool]$Collapsed) {
    $state.settings.collapsed = $Collapsed
    $label = 'Hide chart'
    $ui.CollapseButton.Content = [string][char]0xE70E
    $ui.DetailPanel.Visibility = 'Visible'
    if ($Collapsed) {
        $label = 'Show chart'
        $ui.CollapseButton.Content = [string][char]0xE70D
        $ui.DetailPanel.Visibility = 'Collapsed'
    }
    $ui.CollapseButton.ToolTip = $label
    [Windows.Automation.AutomationProperties]::SetName($ui.CollapseButton, $label)
}

function Set-AlwaysOnTop([bool]$Enabled) {
    $state.settings.alwaysOnTop = $Enabled
    $window.Topmost = $Enabled
    # Without a taskbar button, an unpinned window could be buried with no way back to it.
    $window.ShowInTaskbar = -not $Enabled
    $label = 'Keep on top'
    $ui.PinButton.Content = [string][char]0xE718
    $ui.PinButton.ClearValue([Windows.Controls.Control]::ForegroundProperty)
    if ($Enabled) {
        $label = 'Stop keeping on top'
        $ui.PinButton.Content = [string][char]0xE840
        $ui.PinButton.Foreground = $brushes.Ok
    }
    $ui.PinButton.ToolTip = $label
    [Windows.Automation.AutomationProperties]::SetName($ui.PinButton, $label)
}

function Get-RefreshSeconds {
    [Math]::Min(3600.0, [Math]::Max(10.0, [double]$state.settings.refreshSeconds))
}

function ConvertTo-WholeNumber([string]$Text) {
    $number = 0
    $styles = [Globalization.NumberStyles]'AllowThousands, AllowLeadingWhite, AllowTrailingWhite'
    if ([int]::TryParse($Text, $styles, [Globalization.CultureInfo]::CurrentCulture, [ref]$number)) { $number } else { 0 }
}

function Show-Settings {
    $state.inSettings = $true
    $state.error = $null
    $hasToken = [bool](Get-Token $DataDir)
    $ui.TokenHelp.Text = 'Create a token with read-only Plan access, then paste it here. It is stored encrypted for your Windows account.'
    if ($hasToken) { $ui.TokenHelp.Text = 'A token is saved. Leave this blank to keep it, or paste a new one to replace it.' }
    $ui.CancelButton.Visibility = 'Collapsed'
    if ($hasToken -or $Demo) { $ui.CancelButton.Visibility = 'Visible' }
    $ui.TokenBox.Clear()
    $ui.AllowanceBox.Text = [string]$state.settings.allowance
    $ui.RefreshBox.Text = [string](Get-RefreshSeconds)
    $ui.UsagePanel.Visibility = 'Collapsed'
    $ui.SettingsPanel.Visibility = 'Visible'
    $ui.TitleText.Text = 'Settings'
    $ui.RefreshButton.Visibility = $ui.PinButton.Visibility = $ui.CollapseButton.Visibility = $ui.SettingsButton.Visibility = 'Collapsed'
    Update-Status
}

function Hide-Settings {
    $state.inSettings = $false
    $state.error = $null
    $ui.TokenBox.Clear()
    $ui.SettingsPanel.Visibility = 'Collapsed'
    $ui.UsagePanel.Visibility = 'Visible'
    $ui.TitleText.Text = 'Copilot usage'
    $ui.RefreshButton.Visibility = $ui.PinButton.Visibility = $ui.CollapseButton.Visibility = $ui.SettingsButton.Visibility = 'Visible'
    $window.UpdateLayout()
    Update-Display
}

function Save-SettingsForm {
    $allowance = ConvertTo-WholeNumber $ui.AllowanceBox.Text
    $seconds = ConvertTo-WholeNumber $ui.RefreshBox.Text
    if ($allowance -le 0) {
        $state.error = 'Enter the monthly allowance as a whole number above zero.'
        Update-Status
        return
    }
    if ($seconds -lt 10 -or $seconds -gt 3600) {
        $state.error = 'Enter a refresh interval from 10 to 3,600 seconds.'
        Update-Status
        return
    }
    if (-not $Demo -and $ui.TokenBox.SecurePassword.Length -eq 0 -and -not (Get-Token $DataDir)) {
        $state.error = 'Paste a GitHub token to continue.'
        Update-Status
        return
    }
    if (-not $Demo -and $ui.TokenBox.SecurePassword.Length -gt 0) {
        $token = ConvertTo-SecureString $ui.TokenBox.Password.Trim() -AsPlainText -Force
        Save-Token $DataDir $token
    }
    $state.settings.allowance = $allowance
    $state.settings.refreshSeconds = $seconds
    $refreshTimer.Interval = [timespan]::FromSeconds($seconds)
    Save-State
    Hide-Settings
    Start-Refresh
}

function Start-Refresh([switch]$Quiet) {
    if ($state.worker -or $Demo) { return }
    $token = Get-Token $DataDir
    if (-not $token) { return }
    if (-not $Quiet) { $state.error = $null }
    $progress = [hashtable]::Synchronized(@{ done = 0; total = 0 })
    $shell = [powershell]::Create()
    $null = $shell.AddScript({
            param($ModulePath, $DataDir, $Token, $Progress)
            $ErrorActionPreference = 'Stop'
            Import-Module $ModulePath
            Update-UsageCache -DataDir $DataDir -Token $Token -Progress $Progress
        }).AddArgument($modulePath).AddArgument($DataDir).AddArgument($token).AddArgument($progress)
    $state.worker = @{ shell = $shell; handle = $shell.BeginInvoke(); progress = $progress; quiet = [bool]$Quiet }
    if (-not $Quiet) { $ui.RefreshButton.IsEnabled = $false }
    $pollTimer.Start()
    Update-Status
}

function Complete-Refresh {
    $worker = $state.worker
    $pollTimer.Stop()
    try {
        $state.cache = @($worker.shell.EndInvoke($worker.handle))[-1]
        $state.error = $null
        $state.failures = 0
        $state.retryAt = [datetime]::MinValue
    } catch {
        $failure = $_.Exception
        while ($failure.InnerException) { $failure = $failure.InnerException }
        $state.error = $failure.Message
        # Back off so a bad token or rate limit is not hammered at the normal refresh rate.
        $state.failures++
        $state.retryAt = [datetime]::UtcNow.AddSeconds([Math]::Min(600.0, (Get-RefreshSeconds) * [Math]::Pow(2, $state.failures)))
        # A failed first load may still have saved some days worth showing.
        if (-not $state.cache) { $state.cache = Get-UsageCache $DataDir }
    } finally {
        $worker.shell.Dispose()
        $state.worker = $null
        $ui.RefreshButton.IsEnabled = $true
    }
    if ($state.inSettings) { $state.error = $null; return }
    Update-Display
}

function Set-HoverIndex([int]$Index) {
    if ($Index -ge $state.series.Count) { $Index = -1 }
    if ($Index -eq $state.hover) { return }
    $state.hover = $Index
    Update-Readout
}

$pollTimer = New-Object Windows.Threading.DispatcherTimer
$pollTimer.Interval = [timespan]::FromMilliseconds(200)
$pollTimer.Add_Tick({
        if ($state.worker.handle.IsCompleted) { Complete-Refresh } else { Update-Status }
    })

$refreshTimer = New-Object Windows.Threading.DispatcherTimer
$refreshTimer.Interval = [timespan]::FromSeconds((Get-RefreshSeconds))
$refreshTimer.Add_Tick({
        if (-not $state.inSettings -and [datetime]::UtcNow -ge $state.retryAt) { Start-Refresh -Quiet }
    })

$clockTimer = New-Object Windows.Threading.DispatcherTimer
$clockTimer.Interval = [timespan]::FromSeconds(30)
$clockTimer.Add_Tick({
        if ($state.inSettings) { return }
        Update-Summary
        Update-Status
    })

$ui.Root.Add_MouseLeftButtonDown({ $window.DragMove(); Limit-WindowPosition; Save-State })
$ui.CloseButton.Add_Click({ $window.Close() })
$ui.RefreshButton.Add_Click({ Start-Refresh })
$ui.PinButton.Add_Click({ Set-AlwaysOnTop (-not $state.settings.alwaysOnTop); Save-State })
$ui.SettingsButton.Add_Click({ Show-Settings })
$ui.CancelButton.Add_Click({ Hide-Settings })
$ui.SaveButton.Add_Click({ Save-SettingsForm })
$ui.CreateTokenButton.Add_Click({ Start-Process $tokenUrl })
$ui.ManageCopilotButton.Add_Click({ Start-Process $manageCopilotUrl })
$ui.CollapseButton.Add_Click({
        Set-Collapsed (-not $state.settings.collapsed)
        $window.UpdateLayout()
        Update-Display
        Save-State
    })

foreach ($button in $rangeButtons) {
    $button.IsChecked = $button.Tag -eq $state.settings.range
    $button.Add_Checked({
            param($source)
            $state.settings.range = $source.Tag
            $state.hover = $state.pinned = -1
            Update-Chart
            Save-State
        })
}
foreach ($button in $planButtons) {
    $button.Add_Click({
            param($source)
            if ($source.Tag) { $ui.AllowanceBox.Text = $source.Tag } else { $ui.AllowanceBox.Focus(); $ui.AllowanceBox.SelectAll() }
        })
}
$ui.AllowanceBox.Add_TextChanged({
        $match = $ui.PlanCustom
        foreach ($button in $planButtons) { if ($button.Tag -and $button.Tag -eq $ui.AllowanceBox.Text.Trim()) { $match = $button } }
        $match.IsChecked = $true
    })

$ui.Chart.Add_MouseMove({
        param($source, $e)
        if ($state.slot -gt 0) { Set-HoverIndex ([int][Math]::Floor($e.GetPosition($ui.Chart).X / $state.slot)) }
    })
$ui.Chart.Add_MouseLeave({ Set-HoverIndex -1 })
$ui.Chart.Add_MouseLeftButtonDown({
        param($source, $e)
        $e.Handled = $true
        $null = $ui.Chart.Focus()
        if ($state.pinned -eq $state.hover) { $state.pinned = -1 } else { $state.pinned = $state.hover }
        Update-Readout
    })
$ui.Chart.Add_KeyDown({
        param($source, $e)
        $last = $state.series.Count - 1
        if ($last -lt 0) { return }
        switch ([string]$e.Key) {
            'Left' { $state.pinned = $(if ($state.pinned -lt 0) { $last } else { [Math]::Max(0, $state.pinned - 1) }) }
            'Right' { $state.pinned = [Math]::Min($last, $state.pinned + 1) }
            'Escape' { $state.pinned = -1 }
            default { return }
        }
        $e.Handled = $true
        Update-Readout
    })
$ui.Chart.Add_GotKeyboardFocus({ $ui.ChartFrame.BorderBrush = $brushes.Muted })
$ui.Chart.Add_LostKeyboardFocus({ $ui.ChartFrame.BorderBrush = $brushes.Clear })

$window.Add_SizeChanged({
        param($source, $e)
        if (-not $window.IsLoaded) { return }
        # In the lower half of the screen, grow upward so the bottom edge stays put.
        $center = $window.Top + $e.PreviousSize.Height / 2
        if ($center -gt [Windows.SystemParameters]::PrimaryScreenHeight / 2) { $window.Top -= $e.NewSize.Height - $e.PreviousSize.Height }
        Limit-WindowPosition
    })
$window.Add_Loaded({
        Limit-WindowPosition
        if (-not $Demo -and -not (Get-Token $DataDir)) { Show-Settings } else { Update-Display; Start-Refresh }
        $clockTimer.Start()
        $refreshTimer.Start()
    })
$window.Add_Closing({ Save-State })
$window.Dispatcher.Add_UnhandledException({
        param($source, $e)
        $e.Handled = $true
        Add-Content -LiteralPath (Join-Path $DataDir 'error.log') -Value ('{0:s} {1}' -f (Get-Date), $e.Exception)
        $ui.StatusText.Text = 'Something went wrong. Details are in error.log in the data folder.'
        $ui.StatusText.Visibility = 'Visible'
    })

if ($Demo) { $state.cache = New-DemoCache ([datetime]::UtcNow) } else { $state.cache = Get-UsageCache $DataDir }
Set-Collapsed ([bool]$state.settings.collapsed)
Set-AlwaysOnTop ([bool]$state.settings.alwaysOnTop)
$workArea = [Windows.SystemParameters]::WorkArea
$window.Left = $workArea.Right - $window.Width - 16
$window.Top = $workArea.Top + 16
if ($null -ne $state.settings.left -and $null -ne $state.settings.top) {
    $window.Left = [double]$state.settings.left
    $window.Top = [double]$state.settings.top
}

$null = $window.ShowDialog()
# A refresh still in flight would otherwise keep the hidden process alive.
[Environment]::Exit(0)
