@echo off
title EVO ASSIST - Web Server
color 0A

echo.
echo  ==========================================
echo   EVO ASSIST - Web Server
echo  ==========================================
echo.
echo  Double-click this file to start the server.
echo  Close this window to stop the server.
echo.

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0serve.ps1"

echo.
echo  Server stopped or failed to start.
echo  Check the error above for details.
echo.
pause
