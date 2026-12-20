@echo off
setlocal

set "ROOT=%~dp0"
set "VSWHERE=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe"
set "VSPATH="

if exist "%VSWHERE%" (
    for /f "usebackq tokens=*" %%i in (`"%VSWHERE%" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "VSPATH=%%i"
)
if "%VSPATH%"=="" if exist "%ProgramFiles(x86)%\Microsoft Visual Studio\18\BuildTools\VC\Auxiliary\Build\vcvars64.bat" set "VSPATH=%ProgramFiles(x86)%\Microsoft Visual Studio\18\BuildTools"
if "%VSPATH%"=="" if exist "%ProgramFiles(x86)%\Microsoft Visual Studio\2019\BuildTools\VC\Auxiliary\Build\vcvars64.bat" set "VSPATH=%ProgramFiles(x86)%\Microsoft Visual Studio\2019\BuildTools"
if "%VSPATH%"=="" (
    echo Could not find Visual Studio Build Tools.
    exit /b 1
)

call "%VSPATH%\VC\Auxiliary\Build\vcvars64.bat" >nul
if errorlevel 1 exit /b 1

cd /d "%ROOT%"
cl /nologo /O2 /MT /EHsc /std:c++17 /LD /I src src\main.cpp ^
    /Fe:reaper_track_selection_follows_item_selection.dll ^
    /link /NODEFAULTLIB:MSVCRT user32.lib gdi32.lib ^
    /OUT:reaper_track_selection_follows_item_selection.dll
if errorlevel 1 exit /b 1

del /q main.obj reaper_track_selection_follows_item_selection.exp reaper_track_selection_follows_item_selection.lib 2>nul

set "PLUGINS=%APPDATA%\REAPER\UserPlugins"
if exist "%PLUGINS%" (
    copy /y reaper_track_selection_follows_item_selection.dll "%PLUGINS%\" >nul
    echo Installed to %PLUGINS%\reaper_track_selection_follows_item_selection.dll
)

echo Build OK: %ROOT%reaper_track_selection_follows_item_selection.dll
