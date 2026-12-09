# Native Windows Server / VDS startup template for wtserver.exe (WolfTeam 2016)
# Copy this file to the repository root as start-game.ps1 and fill in your values.
# NEVER commit your real start-game.ps1 with production passwords, tokens, or IPs to Git.

$ErrorActionPreference = 'Continue'

$base = Split-Path -Parent $MyInvocation.MyCommand.Path
$catalogDir = Join-Path $base 'catalog'
$logDir = Join-Path $base 'logs'
New-Item -ItemType Directory -Force -Path $catalogDir, $logDir | Out-Null

# Seed runtime catalog directory from shipped root *.dat files if missing
foreach ($name in @('shopdata.dat', 'setitemdata.dat', 'setitemperiodexception.dat', 'bighitboxitem.dat', 'weapontext.dat', 'exitemtext.dat')) {
    $src = Join-Path $base $name
    $dst = Join-Path $catalogDir $name
    if ((Test-Path $src) -and -not (Test-Path $dst)) {
        Copy-Item $src $dst -Force
    }
}

# Generate or load shared introspection token (used between wtserver and wtpanel)
$tokenFile = Join-Path $base 'introspect.token'
if (Test-Path $tokenFile) {
    $introspectToken = (Get-Content -Raw $tokenFile).Trim()
} else {
    $introspectToken = -join ((1..32) | ForEach-Object { '{0:x2}' -f (Get-Random -Maximum 256) })
    Set-Content -Path $tokenFile -Value $introspectToken -NoNewline -Encoding Ascii
}

# Replace 203.0.113.10 with your VDS public IPv4 (or 127.0.0.1 for local play)
$serverIP = '203.0.113.10'

$env:WT_DATABASE_URL       = 'postgres://wolfteam2016:CHANGE_ME_STRONG_PASSWORD@127.0.0.1:5432/wolfteam2016?sslmode=disable'
$env:WT_LISTEN_HOST        = '0.0.0.0'
$env:WT_INSTANCE_NAME      = 'game'
$env:WT_ADVERTISED_IP      = $serverIP
$env:WT_PUBLIC_IP          = $serverIP
$env:WT_PEER_ENDPOINT_MODE = '2'

# Core game & NyxLauncher ports
$env:WT_BROKER_PORT        = '40706'
$env:WT_GAME_PORT          = '40707'
$env:WT_BOT_PEER_PORT_BASE = '40708'
$env:WT_BUDDY_PORT         = '40709'
$env:WT_RELAY_PORT         = '40710'
$env:WT_RELAY_PORT_BASE    = '41000'
$env:WT_RELAY_PORT_COUNT   = '256'
$env:WT_LOGIN_PORT         = '8444'
$env:WT_PATCH_ENABLED      = 'true'
$env:WT_PATCH_PORT         = '8080'
$env:WT_PATCH_DIR          = Join-Path $base 'patches'
$env:WT_NOTICE_DIR         = Join-Path $base 'servernotice'
$env:WT_INTROSPECT_PORT    = '8091'
$env:WT_INTROSPECT_TOKEN   = $introspectToken

# Gameplay & access flags
$env:WT_PUBLIC_MODE        = 'false'
$env:WT_REQUIRE_LAUNCHER   = 'false'
$env:WT_REQUIRE_DISCORD    = 'false'
$env:WT_CLIENT_GRADE_TABLE = '0'
$env:WT_UNLIMITED_CURRENCY = 'true'

# Data catalog paths
$env:WT_SHOPDATA_PATH      = Join-Path $catalogDir 'shopdata.dat'
$env:WT_LUCKYBOXDATA_PATH  = Join-Path $catalogDir 'bighitboxitem.dat'
$env:WT_EXITEMTEXT_PATH    = Join-Path $catalogDir 'exitemtext.dat'
$env:WT_WEAPONTEXT_PATH    = Join-Path $catalogDir 'weapontext.dat'
$env:WT_PRIDEMARKDATA_PATH = Join-Path $base 'pridemarkdata.dat'
$env:WT_PVEROUNDDATA_PATH  = Join-Path $base 'pverounddata.dat'
$env:WT_CRESTDATA_PATH     = Join-Path $base 'crestdata.dat'
$env:WT_FORGEDATA_PATH     = Join-Path $base 'forge.dat'
$env:WT_CAMPDATA_PATH      = Join-Path $base 'campdata.dat'

# Logging
$env:WT_LOG_PROFILE        = 'default'
$env:WT_LOG_FORMAT         = 'console'
$env:WT_LOG_COLOR          = 'never'

Set-Location $base
$logFile = Join-Path $logDir 'wolf2016-game.log'
cmd.exe /c "`"$base\wtserver.exe`" >> `"$logFile`" 2>&1"
