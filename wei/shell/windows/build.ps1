param(
  [ValidateSet('Debug', 'Release')]
  [string]$Configuration = 'Debug'
)

$ErrorActionPreference = 'Stop'
$root = Resolve-Path (Join-Path $PSScriptRoot '..\..\..')
$buildDir = Join-Path $PSScriptRoot 'build'
New-Item -ItemType Directory -Force $buildDir | Out-Null

$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
if (!(Test-Path $vswhere)) { throw 'Visual Studio Build Tools not found (vswhere.exe missing).' }
$msbuild = & $vswhere -latest -requires Microsoft.Component.MSBuild -find 'MSBuild\**\Bin\MSBuild.exe' | Select-Object -First 1
$vsPath = & $vswhere -latest -property installationPath
if (!$msbuild) {
  $fallbackVsPath = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\2022\BuildTools'
  $fallbackMsbuild = Join-Path $fallbackVsPath 'MSBuild\Current\Bin\MSBuild.exe'
  if (Test-Path $fallbackMsbuild) {
    $msbuild = $fallbackMsbuild
    $vsPath = $fallbackVsPath
  }
}
if (!$msbuild -or !$vsPath) { throw 'MSBuild not found.' }
$vsDevCmd = Join-Path $vsPath 'Common7\Tools\VsDevCmd.bat'

$sqliteVersion = '3540100'
$sqliteDir = Join-Path $buildDir 'sqlite'
$sqliteLib = Join-Path $sqliteDir 'sqlite3.lib'
if (!(Test-Path $sqliteLib)) {
  New-Item -ItemType Directory -Force $sqliteDir | Out-Null
  $zip = Join-Path $sqliteDir "sqlite-amalgamation-$sqliteVersion.zip"
  if (!(Test-Path $zip)) {
    Invoke-WebRequest -UseBasicParsing "https://sqlite.org/2026/sqlite-amalgamation-$sqliteVersion.zip" -OutFile $zip
  }
  Expand-Archive -Force $zip $sqliteDir
  $src = Join-Path $sqliteDir "sqlite-amalgamation-$sqliteVersion"
  Push-Location $src
  try {
    cmd /c "`"$vsDevCmd`" -arch=x64 -host_arch=x64 >NUL && cl /nologo /MT /O2 /DNDEBUG /c sqlite3.c /Fosqlite3.obj && lib /nologo /OUT:`"$sqliteLib`" sqlite3.obj"
    if ($LASTEXITCODE -ne 0) { throw "SQLite build failed with exit code $LASTEXITCODE" }
  } finally {
    Pop-Location
  }
}

$moonInclude = Join-Path $env:USERPROFILE '.moon\include'
New-Item -ItemType Directory -Force $moonInclude | Out-Null
Copy-Item -Force (Join-Path $sqliteDir "sqlite-amalgamation-$sqliteVersion\sqlite3.h") $moonInclude
Copy-Item -Force (Join-Path $sqliteDir "sqlite-amalgamation-$sqliteVersion\sqlite3ext.h") $moonInclude

$moon = Join-Path $env:USERPROFILE '.moon\bin\moon.exe'
if (!(Test-Path $moon)) { $moon = 'moon' }
Push-Location $root
try {
  & $moon build --target native wei/shellmain
  if ($LASTEXITCODE -ne 0) { throw "moon build failed with exit code $LASTEXITCODE" }
} finally {
  Pop-Location
}

# PackageReference restore is driven by MSBuild itself; the Windows App SDK
# packages land in the shared NuGet cache, not a local packages directory.
& $msbuild (Join-Path $PSScriptRoot 'WeiWindows.vcxproj') /t:Restore /v:m
if ($LASTEXITCODE -ne 0) { throw "MSBuild restore failed with exit code $LASTEXITCODE" }
& $msbuild (Join-Path $PSScriptRoot 'WeiWindows.vcxproj') /m /p:Configuration=$Configuration /p:Platform=x64 /v:m
if ($LASTEXITCODE -ne 0) { throw "MSBuild failed with exit code $LASTEXITCODE" }

Write-Host "Built wei/shell/windows/x64/$Configuration/WeiWindows.exe"
