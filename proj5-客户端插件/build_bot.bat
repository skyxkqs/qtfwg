@echo off
setlocal
rem ============================================================
rem  Build the bot-only client DLL: bot\qtzngj.dll
rem  Usage: build_bot.bat [vmp]
rem    vmp : compile with -DUSE_VMP (needs VMProtectSDK32.dll next
rem          to the DLL before packing; default build has no
rem          VMProtect runtime dependency, markers are no-ops)
rem ============================================================
set "ROOT=%~dp0"
set "BOT=%ROOT%bot"
if not defined BDS set "BDS=C:\Program Files (x86)\Embarcadero\Studio\20.0"
set "DCC=%BDS%\bin\dcc32.exe"
set "BRC=%BDS%\bin\brcc32.exe"

if not exist "%DCC%" (echo [ERROR] dcc32.exe not found: "%DCC%" & exit /b 1)
if not exist "%BRC%" (echo [ERROR] brcc32.exe not found: "%BRC%" & exit /b 1)
if not exist "%BOT%\ZhiYuanBot.dpr" (echo [ERROR] bot project not found & exit /b 1)

set "VMPDEF="
if /i "%~1"=="vmp" set "VMPDEF=-DUSE_VMP"

pushd "%BOT%"
"%BRC%" -fo"qtzngj.res" "qtzngj.rc"
if errorlevel 1 goto :fail
"%DCC%" -B -Q %VMPDEF% "ZhiYuanBot.dpr"
if errorlevel 1 goto :fail
if not exist "ZhiYuanBot.dll" goto :fail
rem dcc32 names the output after the .dpr; the shipped name is qtzngj.dll
move /Y "ZhiYuanBot.dll" "qtzngj.dll" >nul
if exist "ZhiYuanBot.map" move /Y "ZhiYuanBot.map" "qtzngj.map" >nul
if exist "ZhiYuanBot.drc" move /Y "ZhiYuanBot.drc" "qtzngj.drc" >nul
echo [OK] %BOT%\qtzngj.dll
popd
exit /b 0

:fail
popd
echo [FAIL] bot build aborted
exit /b 1
