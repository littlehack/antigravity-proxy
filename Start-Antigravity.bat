@echo off
rem ---------------------------------------------------------------------------
rem  Double-click entry point: launches Antigravity through the local HTTP proxy
rem  without enabling TUN mode.
rem
rem  Optional arguments are forwarded to Start-Antigravity.ps1:
rem     Start-Antigravity.bat -Restart
rem     Start-Antigravity.bat -ProxyUrl http://127.0.0.1:7890
rem     Start-Antigravity.bat -Verify
rem ---------------------------------------------------------------------------
setlocal
rem UTF-8 console so the script's Chinese output survives redirection/pipes.
chcp 65001 >nul 2>&1
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%PS%" set "PS=powershell.exe"

"%PS%" -NoProfile -NoLogo -ExecutionPolicy Bypass -File "%~dp0Start-Antigravity.ps1" %*
set "RC=%ERRORLEVEL%"
if not "%RC%"=="0" (
    echo.
    echo [exit code %RC%]
    pause
)
endlocal
