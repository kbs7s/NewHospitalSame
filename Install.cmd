@echo off
rem Double-click to install the Patient Flow server (asks for administrator rights).
rem Options can be added, e.g.:  Install.cmd -Port 8080 -BackupDir E:\HospitalBackups
net session >nul 2>&1
if %errorlevel% neq 0 (
  powershell -NoProfile -Command "Start-Process -Verb RunAs -FilePath '%~f0' -ArgumentList '%*'"
  exit /b
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install-server.ps1" %*
pause
