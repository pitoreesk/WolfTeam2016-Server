<#
.SYNOPSIS
    Automated Native Windows Server / VDS installer for WolfTeam 2016 Server.

.DESCRIPTION
    1. Seeds mutable catalog/*.dat files from canonical root *.dat files.
    2. Creates the PostgreSQL 17 role (wolfteam2016), database, and pgcrypto extension.
    3. Applies sql/postgres.sql and all SQL migrations (010..120) in order.
    4. Applies portable market catalog manifests via wtmarket.exe.
    5. Updates servernotice/NoticeInfo.txt and NoticeVersion.txt with your server IP/port.
    6. Generates a random 64-character hex introspect.token and local start-*.ps1 scripts.
    7. Configures Windows Firewall rules and registers Scheduled Tasks (Game, Panel, Site).

.EXAMPLE
    .\scripts\deploy-windows.ps1 -ServerIP "203.0.113.10" -DbPassword "StrongDbPassword_2026!" -PgSuperPassword "YourPostgresSuperPassword"
#>
param(
    [Parameter(Mandatory = $false)]
    [string]$ServerIP = "127.0.0.1",

    [Parameter(Mandatory = $true)]
    [string]$DbPassword,

    [Parameter(Mandatory = $true)]
    [string]$PgSuperPassword,

    [Parameter(Mandatory = $false)]
    [string]$PsqlPath = "D:\WolfTeam\pgsql\bin\psql.exe",

    [Parameter(Mandatory = $false)]
    [int]$PgPort = 5432,

    [Parameter(Mandatory = $false)]
    [int]$NoticeHttpPort = 8080,

    [Parameter(Mandatory = $false)]
    [string]$SiteDomain = "localhost",

    [Parameter(Mandatory = $false)]
    [switch]$RegisterScheduledTasks
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$base = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$catalogDir = Join-Path $base 'catalog'
$logDir = Join-Path $base 'logs'

if (-not (Test-Path $PsqlPath)) {
    throw "psql.exe not found at '$PsqlPath'. Pass -PsqlPath 'C:\Program Files\PostgreSQL\17\bin\psql.exe' (or your PostgreSQL 17 path)."
}

New-Item -ItemType Directory -Force -Path $catalogDir, $logDir | Out-Null

Write-Output "=== 1. Seeding catalog/*.dat from root *.dat files ==="
foreach ($name in @('shopdata.dat', 'setitemdata.dat', 'setitemperiodexception.dat', 'bighitboxitem.dat', 'weapontext.dat', 'exitemtext.dat')) {
    $src = Join-Path $base $name
    $dst = Join-Path $catalogDir $name
    if ((Test-Path $src) -and -not (Test-Path $dst)) {
        Copy-Item $src $dst -Force
    }
}

Write-Output "=== 2. Creating PostgreSQL role & database (wolfteam2016) ==="
$env:PGPASSWORD = $PgSuperPassword
$escapedPw = $DbPassword.Replace("'", "''")
$roleExists = ("$(& $PsqlPath -h 127.0.0.1 -p $PgPort -U postgres -tAc "SELECT 1 FROM pg_roles WHERE rolname='wolfteam2016'")").Trim()
if ($roleExists -ne '1') {
    & $PsqlPath -h 127.0.0.1 -p $PgPort -U postgres -v ON_ERROR_STOP=1 -c "CREATE ROLE wolfteam2016 LOGIN PASSWORD '$escapedPw';"
} else {
    & $PsqlPath -h 127.0.0.1 -p $PgPort -U postgres -v ON_ERROR_STOP=1 -c "ALTER ROLE wolfteam2016 WITH LOGIN PASSWORD '$escapedPw';"
}
$dbExists = ("$(& $PsqlPath -h 127.0.0.1 -p $PgPort -U postgres -tAc "SELECT 1 FROM pg_database WHERE datname='wolfteam2016'")").Trim()
if ($dbExists -ne '1') {
    & $PsqlPath -h 127.0.0.1 -p $PgPort -U postgres -v ON_ERROR_STOP=1 -c "CREATE DATABASE wolfteam2016 OWNER wolfteam2016;"
}
& $PsqlPath -h 127.0.0.1 -p $PgPort -U postgres -d wolfteam2016 -v ON_ERROR_STOP=1 -c "CREATE EXTENSION IF NOT EXISTS pgcrypto;"

Write-Output "=== 3. Applying sql/postgres.sql and SQL migrations ==="
$env:PGPASSWORD = $DbPassword
$usersTbl = ("$(& $PsqlPath -h 127.0.0.1 -p $PgPort -U wolfteam2016 -d wolfteam2016 -tAc "SELECT to_regclass('public.users')")").Trim()
if ($usersTbl -ne 'users') {
    & $PsqlPath -h 127.0.0.1 -p $PgPort -U wolfteam2016 -d wolfteam2016 -v ON_ERROR_STOP=1 -f (Join-Path $base 'sql\postgres.sql')
}
$migrations = Get-ChildItem (Join-Path $base 'sql\migrations\*.sql') | Sort-Object Name
foreach ($m in $migrations) {
    & $PsqlPath -h 127.0.0.1 -p $PgPort -U wolfteam2016 -d wolfteam2016 -v ON_ERROR_STOP=1 -f $m.FullName | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Migration failed: $($m.Name)" }
}
Write-Output ("Applied {0} SQL migrations." -f $migrations.Count)

Write-Output "=== 4. Applying portable market catalog deployments ==="
$dbUrl = "postgres://wolfteam2016:$([uri]::EscapeDataString($DbPassword))@127.0.0.1:$PgPort/wolfteam2016?sslmode=disable"
$env:WT_DATABASE_URL = $dbUrl
$appliedDir = Join-Path $base 'market-deployments\applied'
$allManifests = @()
if (Test-Path $appliedDir) {
    $allManifests += Get-ChildItem (Join-Path $appliedDir '*.json') -ErrorAction SilentlyContinue
}
$allManifests += Get-ChildItem (Join-Path $base 'market-deployments\*.json') -ErrorAction SilentlyContinue
$allManifests = $allManifests | Sort-Object Name
foreach ($mf in $allManifests) {
    Get-Content -Raw -Path $mf.FullName | & (Join-Path $base 'wtmarket.exe')
    if ($LASTEXITCODE -ne 0) { throw "wtmarket.exe failed on $($mf.Name)" }
}
Write-Output ("Applied {0} market manifests." -f $allManifests.Count)

# Single-process game setup: enable only port 40707 channels by default
& $PsqlPath -h 127.0.0.1 -p $PgPort -U wolfteam2016 -d wolfteam2016 -v ON_ERROR_STOP=1 -c "UPDATE channels SET enabled = false, is_open = false WHERE port <> 40707; UPDATE channels SET enabled = true, is_open = true WHERE port = 40707;" | Out-Null

Write-Output "=== 5. Updating servernotice host & port ==="
$noticeInfoPath = Join-Path $base 'servernotice\NoticeInfo.txt'
Set-Content -Path $noticeInfoPath -Value "$ServerIP`r`n/softnyx/game/Notice/`r`n$NoticeHttpPort" -Encoding Ascii

$noticeVerPath = Join-Path $base 'servernotice\NoticeVersion.txt'
if (Test-Path $noticeVerPath) {
    $lines = Get-Content $noticeVerPath
    if ($lines.Count -ge 3) {
        $lines[0] = $ServerIP
        $lines[1] = '/softnyx/game/Notice/'
        $lines[2] = "$NoticeHttpPort"
        Set-Content -Path $noticeVerPath -Value ($lines -join "`r`n") -Encoding Ascii
    }
}

Write-Output "=== 6. Generating introspect.token and local start-*.ps1 scripts ==="
$tokenFile = Join-Path $base 'introspect.token'
if (Test-Path $tokenFile) {
    $token = (Get-Content -Raw $tokenFile).Trim()
} else {
    $token = -join ((1..32) | ForEach-Object { '{0:x2}' -f (Get-Random -Maximum 256) })
    Set-Content -Path $tokenFile -Value $token -NoNewline -Encoding Ascii
}

foreach ($tpl in @('start-game', 'start-panel', 'start-site')) {
    $content = Get-Content -Raw (Join-Path $base "scripts\$tpl.example.ps1")
    $content = $content.Replace('203.0.113.10', $ServerIP)
    $content = $content.Replace('postgres://wolfteam2016:CHANGE_ME_STRONG_PASSWORD@127.0.0.1:5432/wolfteam2016?sslmode=disable', $dbUrl)
    $content = $content.Replace('wolfteam.example.com', $SiteDomain)
    Set-Content -Path (Join-Path $base "$tpl.ps1") -Value $content -Encoding UTF8
}

Write-Output "=== 7. Ensuring Windows Firewall rules ==="
if (-not (Get-NetFirewallRule -DisplayName 'WolfTeam2016 TCP' -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -DisplayName 'WolfTeam2016 TCP' -Direction Inbound -Protocol TCP -LocalPort 8080,8444,40706,40707,40709 -Action Allow | Out-Null
}
if (-not (Get-NetFirewallRule -DisplayName 'WolfTeam2016 UDP' -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -DisplayName 'WolfTeam2016 UDP' -Direction Inbound -Protocol UDP -LocalPort 40707,40708,40710,41000-41255 -Action Allow | Out-Null
}

if ($RegisterScheduledTasks) {
    Write-Output "=== 8. Registering & starting Scheduled Tasks ==="
    $trigger = New-ScheduledTaskTrigger -AtStartup
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)

    $tasks = @(
        @{ Name = 'WolfTeam-2016-Game';  Script = 'start-game.ps1'  },
        @{ Name = 'WolfTeam-2016-Panel'; Script = 'start-panel.ps1' },
        @{ Name = 'WolfTeam-2016-Site';  Script = 'start-site.ps1'  }
    )
    foreach ($t in $tasks) {
        $scriptPath = Join-Path $base $t.Script
        $act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$scriptPath`"" -WorkingDirectory $base
        Register-ScheduledTask -TaskName $t.Name -Action $act -Trigger $trigger -Settings $settings -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
        Start-ScheduledTask -TaskName $t.Name
    }
}

Write-Output "WolfTeam 2016 installation complete."
