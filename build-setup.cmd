@echo off
rem Builds build\setup\UAW Access Setup.exe (64-bit) with every installed file inside it.
rem Build the parts first: build.cmd (version.dll), build-launcher.cmd (the proxy) and
rem install.ps1 or tools\gen-lua.ps1 + tools\pack-install.ps1 (build\UAWAccess.meg).
setlocal
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul 2>nul
cd /d "%~dp0"
if not exist build\setup mkdir build\setup
rc /nologo /fo build\setup\setup.res src\setup\setup.rc >build\setup\compile.log 2>&1
if errorlevel 1 (type build\setup\compile.log & exit /b 1)
cl /nologo /std:c++17 /EHsc /O2 /MT /W3 /utf-8 /D_CRT_SECURE_NO_WARNINGS src\setup\setup.cpp build\setup\setup.res /Fobuild\setup\setup.obj "/Febuild\setup\UAW Access Setup.exe" /link /SUBSYSTEM:WINDOWS /MANIFEST:NO user32.lib shell32.lib ole32.lib comctl32.lib advapi32.lib >>build\setup\compile.log 2>&1
if errorlevel 1 (type build\setup\compile.log & exit /b 1)
echo Built build\setup\UAW Access Setup.exe
