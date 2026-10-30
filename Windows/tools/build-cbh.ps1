param(
    [Parameter(Mandatory=$true)][string]$LlvmBin,
    [ValidateSet('arm64','x64')][string]$Architecture='arm64',
    [string]$OutputPath=(Join-Path $PSScriptRoot 'cbh-reader.exe')
)
$ErrorActionPreference='Stop'
$target=if($Architecture -eq 'arm64'){'aarch64'}else{'x86_64'}
$sources=(Get-ChildItem (Join-Path $PSScriptRoot 'libcbh\src') -Filter '*.cpp').FullName
$compilerArgs=@('-std=c++20','-O2','-static','-include',(Join-Path $PSScriptRoot 'cbh-windows-compat.h'),'-I',(Join-Path $PSScriptRoot 'libcbh\include'),'-I',(Join-Path $PSScriptRoot 'libcbh'))+$sources+@((Join-Path $PSScriptRoot 'cbh-reader.cpp'),'-o',$OutputPath)
& (Join-Path $LlvmBin "$target-w64-mingw32-clang++.exe") @compilerArgs
if($LASTEXITCODE){throw 'Native build failed.'}
