@echo off
rem Builds build\launcher\VCRUNTIME140.dll (64-bit) for the UAW Launcher.
setlocal
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul 2>nul
cd /d "%~dp0"
if not exist build\launcher mkdir build\launcher
cl /nologo /O2 /MT /W3 /LD src\launcher\proxy.cpp /Fobuild\launcher\proxy.obj /Febuild\launcher\VCRUNTIME140.dll /link /DEF:src\launcher\proxy.def user32.lib /IMPLIB:build\launcher\proxy.lib >build\launcher\compile.log 2>&1
if errorlevel 1 (type build\launcher\compile.log & exit /b 1)
echo Built build\launcher\VCRUNTIME140.dll
