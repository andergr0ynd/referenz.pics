[CmdletBinding()]
param([string]$NsisCompiler = 'makensis.exe')
$ErrorActionPreference = 'Stop'
$desktopRoot = $PSScriptRoot
$repoRoot = Split-Path $desktopRoot
$publishDir = Join-Path $desktopRoot 'artifacts/single-exe'
dotnet publish (Join-Path $desktopRoot 'Referenz.Desktop') -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -p:IncludeAllContentForSelfExtract=true -p:EnableCompressionInSingleFile=true -p:DebugType=None -o $publishDir
if ($LASTEXITCODE -ne 0) { throw 'Desktop publish failed' }
Copy-Item -LiteralPath (Join-Path $publishDir 'Referenz.Desktop.exe') -Destination (Join-Path $repoRoot 'referenz-desktop.exe')
& $NsisCompiler /INPUTCHARSET UTF8 (Join-Path $desktopRoot 'installer/referenz.nsi')
if ($LASTEXITCODE -ne 0) { throw 'Installer build failed' }
