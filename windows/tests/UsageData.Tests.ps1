Import-Module (Join-Path $PSScriptRoot '..\UsageData.psm1') -Force

function New-Response([double]$Credits, [double]$Billed = 0) {
    [pscustomobject]@{ usageItems = @(
            [pscustomobject]@{ model = 'A'; grossQuantity = $Credits * 0.75; netAmount = $Billed }
            [pscustomobject]@{ model = 'B'; grossQuantity = $Credits * 0.25; netAmount = 0 }
        ) }
}

Describe 'Update-UsageCache' {
    $now = [datetime]'2026-12-23T19:00:00'
    $fetch = {
        param($Path)
        $script:calls += $Path
        if ($Path -eq '/user') { return [pscustomobject]@{ login = $script:login } }
        if ($Path -match 'day=') { return New-Response 10 }
        New-Response 230 1.5
    }

    BeforeEach {
        $script:calls = @()
        $script:login = 'octocat'
        Get-ChildItem $TestDrive | Remove-Item -Force
    }

    It 'loads 30 days of history, then only re-fetches days that may still change' {
        $null = Update-UsageCache -DataDir $TestDrive -Token 'x' -NowUtc $now -Fetch $fetch
        @($script:calls -match 'day=').Count | Should Be 30

        $script:calls = @()
        $cache = Update-UsageCache -DataDir $TestDrive -Token 'x' -NowUtc $now.AddMinutes(10) -Fetch $fetch
        ($script:calls -match 'day=' | ForEach-Object { $_ -replace '.*day=' }) -join ',' | Should Be '23,22,21'
        $cache.days.Count | Should Be 30
        $cache.days['2026-12-01'].models['A'] | Should Be 7.5
    }

    It 'covers the whole month on the 31st' {
        $null = Update-UsageCache -DataDir $TestDrive -Token 'x' -NowUtc ([datetime]'2026-12-31T12:00:00') -Fetch $fetch
        @($script:calls -match 'month=12&day=1$').Count | Should Be 1
    }

    It 'discards history belonging to a different account' {
        $null = Update-UsageCache -DataDir $TestDrive -Token 'x' -NowUtc $now -Fetch $fetch
        $script:login = 'hubot'
        $script:calls = @()
        $cache = Update-UsageCache -DataDir $TestDrive -Token 'y' -NowUtc $now -Fetch $fetch
        $cache.login | Should Be 'hubot'
        @($script:calls -match 'users/hubot/.*day=').Count | Should Be 30
    }

    It 'resumes after an interrupted first load' {
        $failing = {
            param($Path)
            if ($Path -match 'day=13$') { throw 'offline' }
            & $fetch $Path
        }
        { Update-UsageCache -DataDir $TestDrive -Token 'x' -NowUtc $now -Fetch $failing } | Should Throw 'offline'
        $script:calls = @()
        $null = Update-UsageCache -DataDir $TestDrive -Token 'x' -NowUtc $now -Fetch $fetch
        # Dec 14-20 were saved and settled; Dec 21-23 can still change.
        @($script:calls -match 'day=').Count | Should Be 23
    }

    It 'treats a day with no usage as zero' {
        $empty = {
            param($Path)
            if ($Path -eq '/user') { return [pscustomobject]@{ login = 'octocat' } }
            [pscustomobject]@{ usageItems = @() }
        }
        $cache = Update-UsageCache -DataDir $TestDrive -Token 'x' -NowUtc $now -Fetch $empty
        (Get-UsageSummary $cache 7000 $now).used | Should Be 0
        @(Get-ModelTotals (Get-UsageSeries $cache '30D' $now)).Count | Should Be 0
    }
}

Describe 'Get-UsageSummary' {
    $cache = @{ month = @{ key = '2026-12'; credits = 3100.0; billed = 0.0 }; days = @{} }

    It 'projects month-end usage from the share of the month elapsed' {
        $summary = Get-UsageSummary $cache 7000 ([datetime]'2026-12-16T12:00:00')
        [Math]::Round($summary.projected) | Should Be 6200
    }

    It 'starts from zero after the monthly reset instead of showing last month' {
        $summary = Get-UsageSummary $cache 7000 ([datetime]'2027-01-01T00:05:00')
        $summary.used | Should Be 0
        $summary.projected | Should Be $null
    }
}

Describe 'Get-ApiErrorMessage' {
    It 'separates a rate limit from a missing permission' {
        Get-ApiErrorMessage 403 '0' | Should Match 'rate limit'
        Get-ApiErrorMessage 403 '4999' | Should Match 'Plan account permission'
    }
}

Describe 'Token storage' {
    It 'round-trips without writing the token in plain text' {
        Save-Token $TestDrive (ConvertTo-SecureString 'github_pat_example' -AsPlainText -Force)
        Get-Token $TestDrive | Should Be 'github_pat_example'
        Get-Content (Join-Path $TestDrive 'token.dat') -Raw | Should Not Match 'github_pat'
    }
}
