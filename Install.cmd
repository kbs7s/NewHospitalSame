@echo off
rem Double-click to install (or update) the Patient Flow server.
rem It asks for administrator rights by itself. Options can be added, e.g.:
rem   Install.cmd -Port 8080 -BackupDir "E:\Hospital Backups"
rem   Install.cmd -CertFile C:\PatientFlowServer\server.pfx   (asks for the password)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install-server.ps1" %*
pause
