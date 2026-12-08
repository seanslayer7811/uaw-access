# Packs a folder of Lua scripts (laid out like Data\Scripts: GUI\..., Library\...) into UAWAccess.meg
# and installs it as the UAWAccess mod in the game folder. Each script gets a header that links every
# global engine command, so new calls (DebugMessage and the like) are available to it.
param(
    [Parameter(Mandatory)][string]$Source,
    [string]$GameDir = 'C:\Users\sean\AppData\Local\Programs\UAW Launcher\Game\Universe At War Earth Assault'
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$stage = Join-Path $root 'build\stage'
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
$links = "if (LuaGlobalCommandLinks) == nil then`r`n`tLuaGlobalCommandLinks = {}`r`nend`r`nfor UAWLinkIndex = 0, 400 do LuaGlobalCommandLinks[UAWLinkIndex] = true end`r`n"
$src = (Resolve-Path $Source).Path
Get-ChildItem $src -Recurse -File -Filter *.lua | ForEach-Object {
    $rel = $_.FullName.Substring($src.Length).TrimStart('\')
    $dest = Join-Path $stage ("Data\Scripts\" + $rel)
    New-Item -ItemType Directory -Force (Split-Path $dest) | Out-Null
    [IO.File]::WriteAllText($dest, $links + [IO.File]::ReadAllText($_.FullName))
}
$meg = Join-Path $root 'build\UAWAccess.meg'
python -I (Join-Path $PSScriptRoot 'megpack.py') $meg $stage
if ($LASTEXITCODE) { throw 'megpack failed' }
if (Get-Process UAWEA -ErrorAction SilentlyContinue) { throw 'The game is running; quit it before installing.' }
$mod = Join-Path $GameDir 'UAWAccess\Data'
New-Item -ItemType Directory -Force $mod | Out-Null
Copy-Item $meg (Join-Path $mod 'UAWAccess.meg') -Force
$mf = (Get-Content (Join-Path $GameDir 'Data\MegaFiles.xml') -Raw).Replace('</Mega_Files>', "<File> Data\UAWAccess.meg </File>`r`n</Mega_Files>")
[IO.File]::WriteAllText((Join-Path $mod 'MegaFiles.xml'), $mf)
'Installed UAWAccess.meg'
