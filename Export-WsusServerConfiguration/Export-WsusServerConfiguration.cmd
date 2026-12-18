@echo off
REM Soubor: Export-WsusServerConfiguration.cmd
REM Projekt: maintenance-wsus
REM Autor: David Nemecek
REM Datum vytvoreni: 2026-12-18
REM Popis: Spusti stejnojmenny .ps1 vedle sebe, preda mu vsechny argumenty (%*) a vrati jeho navratovy kod.
REM DisableDelayedExpansion: vykricnik v ceste instalace se nesmi ztratit pri expanzi.
setlocal DisableDelayedExpansion

set "SCRIPT_DIR=%~dp0"
set "SCRIPT_NAME=%~n0.ps1"
set "SCRIPT_PATH=%SCRIPT_DIR%%SCRIPT_NAME%"
REM Plna cesta k powershell.exe, nezavisle na PATH a pracovni slozce.
set "PS_EXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"

"%PS_EXE%" -ExecutionPolicy Bypass -NoProfile -NonInteractive -File "%SCRIPT_PATH%" %*
exit /b %ERRORLEVEL%
