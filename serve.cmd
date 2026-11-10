@echo off
title EVO ASSIST - Web Server
color 0A

echo.
echo  ==========================================
echo   EVO ASSIST - Web Server
echo  ==========================================
echo.
echo  Double-click this file to start the server.
echo  No administrator rights needed. Press Ctrl+C to stop.
echo.

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0serve.ps1"

rem A clean stop (Ctrl+C) closes the window; keep it open only on an error.
if errorlevel 1 (
  echo.
  echo  Server failed to start. Check the error above for details.
  echo.
  pause
)
