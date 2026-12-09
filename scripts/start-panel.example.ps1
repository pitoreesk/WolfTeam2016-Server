# Native Windows Server / VDS startup template for wtpanel.exe (Admin & Live Telemetry Panel)
# Copy this file to the repository root as start-panel.ps1 and fill in your values.
# NEVER commit your real start-panel.ps1 with production passwords or tokens to Git.

$ErrorActionPreference = 'Continue'

$base = Split-Path -Parent $MyInvocation.MyCommand.Path
$catalogDir = Join-Path $base 'catalog'
$logDir = Join-Path $base 'logs'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null

$tokenFile = Join-Path $base 'introspect.token'
if (-not (Test-Path $tokenFile)) {
    throw "introspect.token not found at $tokenFile. Start wtserver first or generate a 64-char hex token."
}
$introspectToken = (Get-Content -Raw $tokenFile).Trim()

$env:WT_DATABASE_URL         = 'postgres://wolfteam2016:CHANGE_ME_STRONG_PASSWORD@127.0.0.1:5432/wolfteam2016?sslmode=disable'
$env:WT_ADMIN_LISTEN         = '127.0.0.1:8090'
$env:WT_ADMIN_SECURE_COOKIE  = 'false'
$env:WT_TRUSTED_PROXIES      = '127.0.0.1/32'
$env:WT_MARKET_DEPLOY        = 'off'
$env:WT_LIVE_PUBLIC          = 'true'
$env:WT_INTROSPECT_TOKEN     = $introspectToken
$env:WT_INTROSPECT_URLS      = 'game=http://127.0.0.1:8091/state'
$env:WT_ADMIN_SERVICE_URLS   = 'game=http://127.0.0.1:8080/healthz'

$env:WT_SHOPDATA_PATH        = Join-Path $catalogDir 'shopdata.dat'
$env:WT_EXITEMTEXT_PATH      = Join-Path $catalogDir 'exitemtext.dat'
$env:WT_WEAPONTEXT_PATH      = Join-Path $catalogDir 'weapontext.dat'
$env:WT_FORGEDATA_PATH       = Join-Path $base 'forge.dat'
$env:WT_CRESTDATA_PATH       = Join-Path $base 'crestdata.dat'
$env:WT_STRINGTABLE_PATH     = Join-Path $base 'servernotice\stringtable.dat'

Set-Location $base
$logFile = Join-Path $logDir 'wolf2016-panel.log'
cmd.exe /c "`"$base\wtpanel.exe`" >> `"$logFile`" 2>&1"
