<#
  Builds the PriceHistory Feed installer: app\dist\PriceHistoryFeed-Setup-<version>.exe.
  Steps: a PyInstaller folder build (dist\PriceHistoryFeed\, no Python needed to run it)
  with the addon files bundled in, then Inno Setup 6 packs it into one Setup.exe.
  Needs Python 3.10+ on PATH and Inno Setup 6 (winget install JRSoftware.InnoSetup).
  Run from anywhere:
    powershell -ExecutionPolicy Bypass -File app\build.ps1
#>
$ErrorActionPreference = "Stop"
$here = $PSScriptRoot
$root = Split-Path $here -Parent
$venv = Join-Path $here ".venv"
$py = Join-Path $venv "Scripts\python.exe"
$build = Join-Path $here "build"
$dist = Join-Path $here "dist"

$version = (Select-String -Path (Join-Path $here "core.py") -Pattern '^APP_VERSION = "([^"]+)"').Matches[0].Groups[1].Value
if (-not $version) { throw "APP_VERSION not found in core.py" }
$addonVersion = (Select-String -Path (Join-Path $root "PriceHistory.toc") -Pattern '^## Version:\s*(\S+)').Matches[0].Groups[1].Value
Write-Host "PriceHistory Feed $version, bundling the Price History addon $addonVersion"

$iscc = @("$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe", "$env:ProgramFiles\Inno Setup 6\ISCC.exe",
          "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $iscc) { throw "Inno Setup 6 not found. Install it: winget install JRSoftware.InnoSetup" }

if (-not (Test-Path $py)) { python -m venv $venv; if ($LASTEXITCODE) { throw "venv failed" } }
& $py -m pip install --disable-pip-version-check -q -r (Join-Path $here "requirements.txt")
if ($LASTEXITCODE) { throw "pip install failed" }

New-Item -ItemType Directory -Force $build | Out-Null
$ico = Join-Path $build "feed.ico"
& $py (Join-Path $here "feedapp.py") --write-ico $ico
if ($LASTEXITCODE) { throw "icon failed" }

# Windows version resource: the exe's Properties > Details tab.
$v = ($version.Split(".") + @("0", "0", "0", "0"))[0..3] -join ", "
$verFile = Join-Path $build "version.txt"
@"
VSVersionInfo(
  ffi=FixedFileInfo(filevers=($v), prodvers=($v)),
  kids=[StringFileInfo([StringTable('040904B0', [
    StringStruct('CompanyName', 'Price History'),
    StringStruct('FileDescription', 'PriceHistory Feed'),
    StringStruct('FileVersion', '$version'),
    StringStruct('InternalName', 'PriceHistoryFeed'),
    StringStruct('OriginalFilename', 'PriceHistoryFeed.exe'),
    StringStruct('ProductName', 'PriceHistory Feed'),
    StringStruct('ProductVersion', '$version')])]),
    VarFileInfo([VarStruct('Translation', [1033, 1200])])])
"@ | Set-Content -Encoding utf8 $verFile

# The addon files ride along in the bundle's addon\ folder: the .toc, Bindings.xml and every
# file the .toc lists, keeping subfolders such as UI\ (never Data.lua or DataExtra.lua).
$tocFiles = Get-Content (Join-Path $root "PriceHistory.toc") | ForEach-Object { $_.Trim() } |
  Where-Object { $_ -and -not $_.StartsWith("#") -and $_ -notin @("Data.lua", "DataExtra.lua") }
$addon = @("PriceHistory.toc", "Bindings.xml") + $tocFiles | ForEach-Object {
  $src = Join-Path $root $_
  if (-not (Test-Path $src)) { throw "$_ is in PriceHistory.toc but not in the repository" }
  $sub = Split-Path $_ -Parent
  "--add-data"; "$src;$(if ($sub) { "addon\$sub" } else { "addon" })"
}

& $py -m PyInstaller --noconfirm --clean --onedir --windowed --name PriceHistoryFeed `
  --icon $ico --version-file $verFile --paths (Join-Path $root "feed") --paths $here --hidden-import pystray._win32 `
  --hidden-import gui --collect-data sv_ttk `
  @addon --distpath $dist --workpath (Join-Path $build "work") --specpath $build `
  (Join-Path $here "feedapp.py")
if ($LASTEXITCODE) { throw "PyInstaller failed" }

& $iscc /Q "/DAppVersion=$version" (Join-Path $here "installer.iss")
if ($LASTEXITCODE) { throw "Inno Setup failed" }
Get-Item (Join-Path $dist "PriceHistoryFeed-Setup-$version.exe") | Select-Object FullName, Length, LastWriteTime
