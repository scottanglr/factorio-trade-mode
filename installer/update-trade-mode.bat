@echo off
setlocal
if exist "%~dp0bundle.json" (
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0update-trade-mode.ps1" %*
) else (
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0update-trade-mode.ps1" -ModsDir "%~dp0."
)
set "UPDATE_RESULT=%ERRORLEVEL%"
echo.
pause
exit /b %UPDATE_RESULT%
