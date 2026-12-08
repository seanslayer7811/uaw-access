# Installs UAW Launcher Access into the _internal folders of the UAW Launcher and of its Settings helper
# (Important Files\Settings App):
#   VCRUNTIME140.dll        the proxy (build-launcher.cmd), which forwards to
#   vcruntime140_uaw.dll    the program's original VCRUNTIME140.dll, renamed
#   uaw_access\             the Python that runs inside it, and the 64-bit NVDA client
# Works while they are running (a loaded DLL can be renamed); it takes effect on their next start.
# -Uninstall puts the originals back.
param([switch]$Uninstall,
      [string]$LauncherDir = 'C:\Users\sean\AppData\Local\Programs\UAW Launcher')
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$stamp = Get-Date -Format 'yyyyMMddHHmmss'
$targets = @(
    @{ Name = 'launcher'; Dir = (Join-Path $LauncherDir '_internal'); Backup = 'backup-launcher-VCRUNTIME140.dll' },
    @{ Name = 'settings helper'; Dir = (Join-Path $LauncherDir 'Important Files\Settings App\_internal'); Backup = 'backup-settings-VCRUNTIME140.dll' }
)

function Is-Proxy($path) {
    if (-not (Test-Path $path)) { return $false }
    return [IO.File]::ReadAllText($path) -match 'vcruntime140_uaw'
}

foreach ($t in $targets) {
    $int = $t.Dir
    if (-not (Test-Path $int)) { "Skipped the $($t.Name): $int not found"; continue }
    $proxy = Join-Path $int 'VCRUNTIME140.dll'
    $real = Join-Path $int 'vcruntime140_uaw.dll'
    if ($Uninstall) {
        if (-not (Test-Path $real)) { "The $($t.Name): not installed"; continue }
        if (Test-Path $proxy) { Rename-Item $proxy "VCRUNTIME140.uaw-old-$stamp" }
        Rename-Item $real 'VCRUNTIME140.dll'
        "The $($t.Name): uninstalled (restart it; the old proxy file can be deleted once it is closed)"
        continue
    }
    if (-not (Test-Path $real)) {
        if (Is-Proxy $proxy) { throw "$($t.Name): VCRUNTIME140.dll is a proxy but the original is missing" }
        Copy-Item $proxy (Join-Path $root $t.Backup) -Force
        Rename-Item $proxy 'vcruntime140_uaw.dll'
        "The $($t.Name): kept the original as vcruntime140_uaw.dll"
    }
    $newProxy = Join-Path $root 'build\launcher\VCRUNTIME140.dll'
    if (-not (Test-Path $proxy) -or (Get-FileHash $proxy).Hash -ne (Get-FileHash $newProxy).Hash) {
        # Replace an older proxy: move it aside (it may be in use), then copy the new one.
        if (Test-Path $proxy) { Rename-Item $proxy "VCRUNTIME140.uaw-old-$stamp" }
        Copy-Item $newProxy $proxy
        "The $($t.Name): installed VCRUNTIME140.dll (proxy)"
    }
    $dest = Join-Path $int 'uaw_access'
    New-Item -ItemType Directory -Force $dest | Out-Null
    Copy-Item (Join-Path $root 'src\launcher\uaw_access\*.py') $dest -Force
    $nvda = 'C:\Users\sean\Projects\inzoi-native\nvda\x64\nvdaControllerClient.dll'
    if (-not (Test-Path (Join-Path $dest 'nvdaControllerClient.dll'))) { Copy-Item $nvda $dest }
    "The $($t.Name): installed uaw_access\ (scripts and 64-bit NVDA client)"
    # Old proxies that are no longer in use.
    Get-ChildItem $int -Filter 'VCRUNTIME140.uaw-old-*' | ForEach-Object { try { Remove-Item $_.FullName -ErrorAction Stop } catch {} }
}
'Log: ' + (Join-Path $env:LOCALAPPDATA 'UAW Access\launcher.log')
