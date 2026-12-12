<#
  Copies the homeserver's price feed into the PriceHistory addon folder.
  Task Scheduler runs it every 2 minutes. Each run reads the small status.json and
  downloads Data.lua only when the server has rendered a new one. /reload in game
  to load it. The current Data.lua is only replaced by a complete, valid download.
#>
param(
  [string]$Feed = "http://192.168.1.13:8080",
  [string]$AddonDir = "C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\PriceHistory",
  [switch]$Force
)
$ErrorActionPreference = "Stop"
# File -> global it must define. Both are replaced together only when both downloads are valid.
$files = [ordered]@{ "Data.lua" = "PriceHistory_Data"; "DataExtra.lua" = "PriceHistory_Extra" }
$target = Join-Path $AddonDir "Data.lua"
$log = Join-Path $PSScriptRoot "sync.log"
$state = Join-Path $PSScriptRoot "last-rendered.txt"

function Write-Log($msg) { "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $msg" | Add-Content -Path $log -Encoding utf8 }

try {
  $status = Invoke-RestMethod -Uri "$Feed/status.json" -UseBasicParsing -TimeoutSec 15
  $rendered = [string]$status.rendered
  $last = if (Test-Path $state) { (Get-Content $state -Raw).Trim() } else { "" }
  if (-not $Force -and $rendered -eq $last -and (Test-Path $target)) { exit 0 }

  $total = 0
  foreach ($name in $files.Keys) {
    $tmp = Join-Path $AddonDir ".$name.download"
    $resp = Invoke-WebRequest -Uri "$Feed/$name" -OutFile $tmp -UseBasicParsing -TimeoutSec 120 -PassThru
    $size = (Get-Item $tmp).Length
    $text = [IO.File]::ReadAllText($tmp)
    $len = $resp.Headers["Content-Length"]
    if ($size -lt 100KB -or ($len -and [int64]$len -ne $size) -or
        -not $text.StartsWith("$($files[$name])={") -or -not $text.TrimEnd().EndsWith("}")) {
      throw "$name download looks incomplete ($size bytes), keeping the current files"
    }
    $total += $size
  }
  foreach ($name in $files.Keys) { Move-Item -Force (Join-Path $AddonDir ".$name.download") (Join-Path $AddonDir $name) }
  Set-Content -Path $state -Value $rendered -Encoding ascii
  $scan = if ($status.scanned) { ([DateTimeOffset]::FromUnixTimeSeconds([int64]$status.scanned)).LocalDateTime.ToString("HH:mm") } else { "?" }
  Write-Log "updated Data.lua + DataExtra.lua ($([math]::Round($total / 1MB, 1)) MB, scan of $scan, $($status.items) items)"
} catch {
  foreach ($name in $files.Keys) { Remove-Item (Join-Path $AddonDir ".$name.download") -ErrorAction SilentlyContinue }
  # Log a failure once per outage, not every 2 minutes.
  $msg = "failed: $($_.Exception.Message)"
  $prev = if (Test-Path $log) { Get-Content $log -Tail 1 } else { "" }
  if ($prev -notlike "*$msg") { Write-Log $msg }
  exit 1
}
