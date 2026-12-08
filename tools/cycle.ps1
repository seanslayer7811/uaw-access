# Development loop: after the game has been quit, install the current DLL and Lua, then start the game again.
param([string]$Source = '', [switch]$NoLaunch,
      [string]$GameDir = 'C:\Users\sean\AppData\Local\Programs\UAW Launcher\Game\Universe At War Earth Assault')
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
Push-Location $root
try {
    for ($i = 0; $i -lt 30 -and (Get-Process UAWEA -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 500 }
    if (Get-Process UAWEA -ErrorAction SilentlyContinue) { throw 'The game is still running. Quit it first.' }
    Copy-Item build\version.dll $GameDir -Force
    Copy-Item nvda\nvdaControllerClient.dll $GameDir -Force
    if (-not $Source) { & (Join-Path $PSScriptRoot 'gen-lua.ps1') -GameDir $GameDir; $Source = 'build\lua' }
    & (Join-Path $PSScriptRoot 'pack-install.ps1') -Source $Source -GameDir $GameDir
    if (-not $NoLaunch) { & (Join-Path $PSScriptRoot 'launch.ps1') -GameDir $GameDir }
} finally { Pop-Location }

