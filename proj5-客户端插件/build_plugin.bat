@echo off
setlocal
rem ============================================================
rem  Build the full client plugin: plugin\AntiCheatPlug_template.dll
rem  (anti-cheat + smart-bot; bot units are compiled from ..\bot)
rem  Usage: build_plugin.bat [vmp]
rem    vmp : compile with -DUSE_VMP (needs VMProtectSDK32.dll next
rem          to the DLL before packing; default build has no
rem          VMProtect runtime dependency, markers are no-ops)
rem ============================================================
set "ROOT=%~dp0"
set "PLG=%ROOT%plugin"
if not defined BDS set "BDS=C:\Program Files (x86)\Embarcadero\Studio\20.0"
set "DCC=%BDS%\bin\dcc32.exe"
set "BRC=%BDS%\bin\brcc32.exe"

if not exist "%DCC%" (echo [ERROR] dcc32.exe not found: "%DCC%" & exit /b 1)
if not exist "%BRC%" (echo [ERROR] brcc32.exe not found: "%BRC%" & exit /b 1)
if not exist "%PLG%\AntiCheatPlug_template.dpr" (echo [ERROR] plugin project not found & exit /b 1)
if not exist "%ROOT%bot\uVmpMark.pas" (echo [ERROR] shared bot units not found in ..\bot & exit /b 1)

set "VMPDEF="
if /i "%~1"=="vmp" set "VMPDEF=-DUSE_VMP"

pushd "%PLG%"
"%BRC%" -fo"AntiCheatPlug_template.res" "AntiCheatPlug_template.rc"
if errorlevel 1 goto :fail
"%DCC%" -B -Q %VMPDEF% "AntiCheatPlug_template.dpr"
if errorlevel 1 goto :fail
if not exist "AntiCheatPlug_template.dll" goto :fail
echo [OK] %PLG%\AntiCheatPlug_template.dll
popd
exit /b 0

:fail
popd
echo [FAIL] plugin build aborted
exit /b 1
