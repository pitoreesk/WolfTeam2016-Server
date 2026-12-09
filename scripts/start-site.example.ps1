# Native Windows Server / VDS startup template for wtsite.exe (Player Registration & Web Portal)
# Copy this file to the repository root as start-site.ps1 and fill in your values.
# NEVER commit your real start-site.ps1 with production passwords or domains to Git.

$ErrorActionPreference = 'Continue'

$base = Split-Path -Parent $MyInvocation.MyCommand.Path
$catalogDir = Join-Path $base 'catalog'
$logDir = Join-Path $base 'logs'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null

$env:WT_DATABASE_URL           = 'postgres://wolfteam2016:CHANGE_ME_STRONG_PASSWORD@127.0.0.1:5432/wolfteam2016?sslmode=disable'
$env:WT_SITE_LISTEN            = '127.0.0.1:8095'
$env:WT_SITE_NAME              = 'WolfTeam 2016'
$env:WT_SITE_DOMAIN            = 'wolfteam.example.com'
$env:WT_SITE_PUBLIC_URL        = 'https://wolfteam.example.com'
$env:WT_SITE_LOADER_URL        = 'https://wolfteam.example.com/downloads/wtloader.exe'
$env:WT_SITE_LIVE_URL          = 'http://127.0.0.1:8090/api/canli/ozet'
$env:WT_SITE_SECURE_COOKIE     = 'false'
$env:WT_SITE_OPEN_REGISTRATION = 'true'
$env:WT_UNLIMITED_CURRENCY     = 'true'
$env:WT_TRUSTED_PROXIES        = '127.0.0.1/32'
$env:WT_REQUIRE_DISCORD        = 'false'

$env:WT_SHOPDATA_PATH          = Join-Path $catalogDir 'shopdata.dat'
$env:WT_LUCKYBOXDATA_PATH      = Join-Path $catalogDir 'bighitboxitem.dat'
$env:WT_EXITEMTEXT_PATH        = Join-Path $catalogDir 'exitemtext.dat'
$env:WT_WEAPONTEXT_PATH        = Join-Path $catalogDir 'weapontext.dat'
$env:WT_CRESTDATA_PATH         = Join-Path $base 'crestdata.dat'

Set-Location $base
$logFile = Join-Path $logDir 'wolf2016-site.log'
cmd.exe /c "`"$base\wtsite.exe`" >> `"$logFile`" 2>&1"
