<#
  Builds dist\PriceHistoryFeed.exe: one file, no Python needed to run it.
  Needs Python 3.10+ on PATH for the build only. Run from anywhere:
    powershell -ExecutionPolicy Bypass -File app\build.ps1
#>
$ErrorActionPreference = "Stop"
$here = $PSScriptRoot
$venv = Join-Path $here ".venv"
$py = Join-Path $venv "Scripts\python.exe"
$build = Join-Path $here "build"

if (-not (Test-Path $py)) { python -m venv $venv; if ($LASTEXITCODE) { throw "venv failed" } }
& $py -m pip install --disable-pip-version-check -q -r (Join-Path $here "requirements.txt")
if ($LASTEXITCODE) { throw "pip install failed" }

New-Item -ItemType Directory -Force $build | Out-Null
$ico = Join-Path $build "feed.ico"
& $py (Join-Path $here "feedapp.py") --write-ico $ico
if ($LASTEXITCODE) { throw "icon failed" }

& $py -m PyInstaller --noconfirm --clean --onefile --windowed --name PriceHistoryFeed `
  --icon $ico --paths (Join-Path $here "..\feed") --hidden-import pystray._win32 `
  --distpath (Join-Path $here "dist") --workpath (Join-Path $build "work") --specpath $build `
  (Join-Path $here "feedapp.py")
if ($LASTEXITCODE) { throw "PyInstaller failed" }
Get-Item (Join-Path $here "dist\PriceHistoryFeed.exe") | Select-Object FullName, Length, LastWriteTime
