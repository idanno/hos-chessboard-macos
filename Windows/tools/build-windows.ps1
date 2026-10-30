param(
    [Parameter(Mandatory=$true)][string]$DotnetPath,
    [Parameter(Mandatory=$true)][string]$LlvmBin,
    [Parameter(Mandatory=$true)][string]$StockfishArm64,
    [Parameter(Mandatory=$true)][string]$StockfishX64
)
$ErrorActionPreference='Stop'
$projectRoot=Split-Path $PSScriptRoot -Parent
$nativeSources=(Get-ChildItem (Join-Path $projectRoot 'Vendor\libcbh\src') -Filter '*.cpp').FullName
foreach($architecture in @('arm64','x64')){
    $target=if($architecture -eq 'arm64'){'aarch64'}else{'x86_64'}
    $destination=Join-Path $projectRoot "build\win-$architecture"
    New-Item -ItemType Directory -Force -Path $destination | Out-Null
    & $DotnetPath publish (Join-Path $projectRoot 'src\HOS.Board.csproj') -c Release -r "win-$architecture" --self-contained true -o $destination
    if($LASTEXITCODE){throw "$architecture .NET build failed."}
    $compilerArgs=@('-std=c++20','-O2','-static','-include',(Join-Path $PSScriptRoot 'cbh-windows-compat.h'),'-I',(Join-Path $projectRoot 'Vendor\libcbh\include'),'-I',(Join-Path $projectRoot 'Vendor\libcbh'))+$nativeSources+@((Join-Path $PSScriptRoot 'cbh-reader.cpp'),'-o',(Join-Path $destination 'cbh-reader.exe'))
    & (Join-Path $LlvmBin "$target-w64-mingw32-clang++.exe") @compilerArgs
    if($LASTEXITCODE){throw "$architecture CBH build failed."}
    $engine=if($architecture -eq 'arm64'){$StockfishArm64}else{$StockfishX64}
    Copy-Item -LiteralPath $engine -Destination (Join-Path $destination 'stockfish.exe')
    Set-Content -LiteralPath (Join-Path $destination 'portable.txt') -Value 'Recordings and preferences are kept in the Data folder beside the app.'
    Copy-Item -LiteralPath (Join-Path $projectRoot 'README.md') -Destination $destination
    Copy-Item -LiteralPath (Join-Path $projectRoot 'THIRD-PARTY-NOTICES.txt') -Destination $destination
    & (Join-Path $PSScriptRoot 'package-content.ps1') -Destination $destination
    Write-Output "Built $destination"
}

