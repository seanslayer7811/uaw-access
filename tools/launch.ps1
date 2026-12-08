# Starts Universe at War with the UAW Access mod (development launch, same as the launcher's Play but with MODPATH).
param([string]$GameDir = 'C:\Users\sean\AppData\Local\Programs\UAW Launcher\Game\Universe At War Earth Assault')
for ($i = 0; $i -lt 20 -and (Get-Process UAWEA -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 500 }
if (Get-Process UAWEA -ErrorAction SilentlyContinue) { throw 'The game is still running. Quit it first.' }
Start-Process -FilePath (Join-Path $GameDir 'UAWEA.exe') -ArgumentList 'MODPATH=UAWAccess' -WorkingDirectory $GameDir
'Launched'
