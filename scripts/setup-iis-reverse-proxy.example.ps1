<#
.SYNOPSIS
    Optional IIS + URL Rewrite 2.1 + ARR 3.0 reverse proxy setup for WolfTeam 2016 Web Portal & NyxLauncher Patcher.

.DESCRIPTION
    Routes:
    - NyxLauncher endpoints (fetch.dll, patches/*, wolftu-launcher.html, launcher.aspx, softnyx/game/Notice/*) -> http://127.0.0.1:8080 (wtserver)
    - /downloads/* -> local static downloads directory
    - All other web traffic -> http://127.0.0.1:8095 (wtsite)
#>
param(
    [Parameter(Mandatory = $true)]
    [string]$Domain,

    [Parameter(Mandatory = $false)]
    [string]$SiteRoot = "C:\HostingSpaces\WolfTeam2016Site",

    [Parameter(Mandatory = $false)]
    [string]$DownloadsDir = "D:\WolfTeam\downloads"
)

$ErrorActionPreference = 'Stop'
Import-Module WebAdministration

New-Item -ItemType Directory -Force -Path $SiteRoot, "$SiteRoot\.well-known\acme-challenge", $DownloadsDir | Out-Null

# Enable IIS ARR Proxy
Set-WebConfigurationProperty -pspath 'MACHINE/WEBROOT/APPHOST' -filter 'system.webServer/proxy' -name 'enabled' -value 'True'
Set-WebConfigurationProperty -pspath 'MACHINE/WEBROOT/APPHOST' -filter 'system.webServer/proxy' -name 'preserveHostHeader' -value 'True'
Set-WebConfigurationProperty -pspath 'MACHINE/WEBROOT/APPHOST' -filter 'system.webServer/proxy' -name 'reverseRewriteHostInResponseHeaders' -value 'False'

if (-not (Get-Website -Name 'WolfTeam2016Site' -ErrorAction SilentlyContinue)) {
    New-Website -Name 'WolfTeam2016Site' -PhysicalPath $SiteRoot -Port 80 -HostHeader $Domain -Force | Out-Null
}
if (-not (Get-WebVirtualDirectory -Site 'WolfTeam2016Site' -Name 'downloads' -ErrorAction SilentlyContinue)) {
    New-WebVirtualDirectory -Site 'WolfTeam2016Site' -Name 'downloads' -PhysicalPath $DownloadsDir | Out-Null
}
icacls $DownloadsDir /grant "IIS_IUSRS:(OI)(CI)R" /T /Q | Out-Null

$webConfig = @'
<?xml version="1.0" encoding="UTF-8"?>
<configuration>
  <system.webServer>
    <security>
      <requestFiltering>
        <requestLimits maxAllowedContentLength="4294967295" />
      </requestFiltering>
    </security>
    <rewrite>
      <rules>
        <rule name="AllowLetsEncrypt" stopProcessing="true">
          <match url="^\.well-known/" />
          <action type="None" />
        </rule>
        <rule name="AllowDownloads" stopProcessing="true">
          <match url="^downloads/" />
          <action type="None" />
        </rule>
        <rule name="ProxyNyxPatcher" stopProcessing="true">
          <match url="^(fetch\.dll|patches/.*|wolftu-launcher\.html|launcher\.aspx|launchers/softnyx/.*|WSLuncher/.*|softnyx/game/Notice/.*)$" ignoreCase="true" />
          <action type="Rewrite" url="http://127.0.0.1:8080/{R:1}" />
        </rule>
        <rule name="ProxyToWtSite" stopProcessing="true">
          <match url="(.*)" />
          <action type="Rewrite" url="http://127.0.0.1:8095/{R:1}" />
        </rule>
      </rules>
    </rewrite>
  </system.webServer>
  <location path="fetch.dll">
    <system.webServer>
      <security>
        <requestFiltering>
          <fileExtensions>
            <remove fileExtension=".dll" />
            <add fileExtension=".dll" allowed="true" />
          </fileExtensions>
        </requestFiltering>
      </security>
    </system.webServer>
  </location>
</configuration>
'@
Set-Content -Path (Join-Path $SiteRoot 'web.config') -Value $webConfig -Encoding UTF8
Start-Website -Name 'WolfTeam2016Site' -ErrorAction SilentlyContinue
Write-Output "IIS reverse proxy configured for $Domain -> wtsite (8095) & wtserver patcher (8080)."
