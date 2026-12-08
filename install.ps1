# Installs UAW Access into the Universe at War folder so the game loads it however it is started
# (the UAW Launcher's Play button passes no MODPATH). -Uninstall removes it and restores what it changed.
#
# Installs: version.dll and nvdaControllerClient.dll next to UAWEA.exe, Data\UAWAccess.meg, and one
# line in Data\MegaFiles.xml naming that meg (the original is kept in backup-game-files).
param([switch]$Uninstall,
      [string]$GameDir = 'C:\Users\sean\AppData\Local\Programs\UAW Launcher\Game\Universe At War Earth Assault')
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$backup = Join-Path $root 'backup-game-files'
if (-not (Test-Path (Join-Path $GameDir 'UAWEA.exe'))) { throw "UAWEA.exe not found in $GameDir" }
if (Get-Process UAWEA -ErrorAction SilentlyContinue) { throw 'Close Universe at War first.' }
New-Item -ItemType Directory -Force $backup | Out-Null

$megaFiles = Join-Path $GameDir 'Data\MegaFiles.xml'
$line = '<File> Data\UAWAccess.meg </File>'

if ($Uninstall) {
    foreach ($name in 'version.dll', 'nvdaControllerClient.dll', 'Data\UAWAccess.meg') {
        $p = Join-Path $GameDir $name
        if (Test-Path $p) { Remove-Item $p -Force; "Removed $name" }
    }
    $saved = Join-Path $backup 'MegaFiles.xml'
    if (Test-Path $saved) { Copy-Item $saved $megaFiles -Force; "Restored Data\MegaFiles.xml" }
    else { (Get-Content $megaFiles -Raw).Replace("$line`r`n", '') | Set-Content $megaFiles -NoNewline -Encoding ascii; "Removed the UAW Access line from Data\MegaFiles.xml" }
    return
}

# Build the Lua archive from the current sources.
& (Join-Path $root 'tools\gen-lua.ps1') -GameDir $GameDir | Out-Host
& (Join-Path $root 'tools\pack-install.ps1') -Source (Join-Path $root 'build\lua') -GameDir $GameDir | Out-Null

$files = @(
    @{ Src = (Join-Path $root 'build\version.dll'); Dest = 'version.dll' },
    @{ Src = (Join-Path $root 'nvda\nvdaControllerClient.dll'); Dest = 'nvdaControllerClient.dll' },
    @{ Src = (Join-Path $root 'build\UAWAccess.meg'); Dest = 'Data\UAWAccess.meg' }
)
foreach ($f in $files) {
    $dest = Join-Path $GameDir $f.Dest
    Copy-Item $f.Src $dest -Force
    if ((Get-FileHash $dest).Hash -ne (Get-FileHash $f.Src).Hash) { throw "$($f.Dest) did not copy completely." }
    "Installed $($f.Dest)"
}

$text = Get-Content $megaFiles -Raw
if ($text -notmatch [regex]::Escape('Data\UAWAccess.meg')) {
    $saved = Join-Path $backup 'MegaFiles.xml'
    if (-not (Test-Path $saved)) { Copy-Item $megaFiles $saved }
    # Last in the list, so its scripts replace the game's own.
    $text = $text.Replace('</Mega_Files>', "$line`r`n</Mega_Files>")
    [IO.File]::WriteAllText($megaFiles, $text)
    'Added Data\UAWAccess.meg to Data\MegaFiles.xml'
} else { 'Data\MegaFiles.xml already lists UAWAccess.meg' }
"Log: $env:LOCALAPPDATA\UAW Access\game.log"
