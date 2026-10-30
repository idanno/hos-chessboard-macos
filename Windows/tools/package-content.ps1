param([Parameter(Mandatory=$true)][string]$Destination)
$ErrorActionPreference='Stop'
$projectRoot=Split-Path $PSScriptRoot -Parent
New-Item -ItemType Directory -Force -Path $Destination | Out-Null
foreach($filename in @('README.md','THIRD-PARTY-NOTICES.txt')){Copy-Item -LiteralPath (Join-Path $projectRoot $filename) -Destination $Destination -Force}
foreach($directory in @('licenses','StockfishSource')){Copy-Item -LiteralPath (Join-Path $projectRoot $directory) -Destination $Destination -Recurse -Force}
$nativeDestination=Join-Path $Destination 'ChessBaseSource'
New-Item -ItemType Directory -Force -Path $nativeDestination | Out-Null
Copy-Item -LiteralPath (Join-Path $projectRoot 'Vendor\libcbh') -Destination $nativeDestination -Recurse -Force
foreach($filename in @('cbh-reader.cpp','cbh-windows-compat.h','build-cbh.ps1')){Copy-Item -LiteralPath (Join-Path $PSScriptRoot $filename) -Destination $nativeDestination -Force}
Set-Content -LiteralPath (Join-Path $nativeDestination 'README.txt') -Value 'Build with LLVM-MinGW 20261020 UCRT: pwsh -File build-cbh.ps1 -LlvmBin C:\tools\llvm-mingw\bin -Architecture arm64 (or x64). The output is cbh-reader.exe. The helper and libcbh use GPL-2.0-or-later; see libcbh\LICENSE. Full application sources and build instructions are in the Windows folder of https://github.com/idanno/hos-chessboard-macos/tree/windows-11.'
Set-Content -LiteralPath (Join-Path $Destination 'portable.txt') -Value 'Recordings and preferences are kept in the Data folder beside the app.'
Copy-Item -LiteralPath (Join-Path $projectRoot 'licenses\dotnet-runtime-LICENSE.txt') -Destination (Join-Path $Destination 'LICENSE.txt') -Force
Copy-Item -LiteralPath (Join-Path $projectRoot 'licenses\dotnet-runtime-ThirdPartyNotices.txt') -Destination (Join-Path $Destination 'ThirdPartyNotices.txt') -Force
