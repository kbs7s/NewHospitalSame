<#
.SYNOPSIS
  Installs the Patient Flow server on this PC so it starts automatically
  with Windows and keeps running.

.DESCRIPTION
  - Copies hospital_server.exe to -InstallDir (default C:\PatientFlowServer),
    and the browser version (web\ folder) beside it when it is in the package.
  - Keeps the database in -DataDir (default <InstallDir>\data). If a
    hospital.db is already there it is used as-is; it is NEVER replaced
    or deleted by this script.
  - Registers a Windows Scheduled Task "Patient Flow Server" that starts
    at boot (before anyone signs in), runs as SYSTEM, has no time limit
    and restarts automatically if the server stops.
  - Adds an inbound firewall rule for the port on Private and Domain
    networks only (never Public), so phones/PCs on the hospital
    WiFi/LAN can connect.
  - Starts the server now.

  Run from an elevated PowerShell (or double-click Install.cmd):
    .\install-server.ps1
    .\install-server.ps1 -Port 8080 -BackupDir E:\HospitalBackups
    .\install-server.ps1 -LogDir D:\PatientFlowLogs   # logs elsewhere (default <DataDir>\logs)
    .\install-server.ps1 -DryRun      # show what would happen, change nothing

  Re-running it updates the exe and settings in place.
#>
[CmdletBinding()]
param(
  [string]$InstallDir = 'C:\PatientFlowServer',
  [string]$DataDir,
  [int]$Port = 8080,
  [string]$BackupDir,
  [int]$BackupHours = 24,
  [int]$BackupKeep = 30,
  # Log files (server.log + 4 older, ~5 MB each). Default: <DataDir>\logs.
  [string]$LogDir,
  # Optional HTTPS: a .pfx from make-selfsigned-cert.ps1 (+ its password),
  # or a PEM certificate + -KeyFile.
  [string]$CertFile,
  [string]$KeyFile,
  [string]$CertPassword,
  [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$TaskName = 'Patient Flow Server'
$RuleName = "Patient Flow Server (TCP $Port)"
if (-not $DataDir) { $DataDir = Join-Path $InstallDir 'data' }
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$exeSource = Join-Path $here 'hospital_server.exe'
$exeTarget = Join-Path $InstallDir 'hospital_server.exe'

function Step($text, [scriptblock]$action) {
  if ($DryRun) { Write-Host "[dry run] $text" -ForegroundColor Cyan }
  else { Write-Host "-> $text"; & $action }
}

if (-not $DryRun) {
  $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).
    IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  if (-not $admin) { throw 'Please run as Administrator (right-click Install.cmd > Run as administrator).' }
}
if (-not (Test-Path $exeSource)) { throw "hospital_server.exe not found next to this script ($here)." }
if ($Port -lt 1 -or $Port -gt 65535) { throw "Invalid port $Port" }

# Server arguments (see bin/server.dart --help).
$serverArgs = @('--port', $Port, '--db', "`"$(Join-Path $DataDir 'hospital.db')`"",
                '--backup-hours', $BackupHours, '--backup-keep', $BackupKeep)
if ($BackupDir) { $serverArgs += @('--backup-dir', "`"$BackupDir`"") }
if ($LogDir) { $serverArgs += @('--log-dir', "`"$LogDir`"") }
if ($CertFile) {
  if (-not (Test-Path $CertFile)) { throw "Certificate not found: $CertFile" }
  $serverArgs += @('--cert', "`"$CertFile`"")
  if ($KeyFile) { $serverArgs += @('--key', "`"$KeyFile`"") }
  if ($CertPassword) { $serverArgs += @('--cert-password', "`"$CertPassword`"") }
}
$argLine = $serverArgs -join ' '

Step "Stop the running server (if any)" {
  if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
  }
  Get-Process hospital_server -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $exeTarget } |
    Stop-Process -Force -ErrorAction SilentlyContinue
}

Step "Create $InstallDir and $DataDir" {
  New-Item -ItemType Directory -Force -Path $InstallDir, $DataDir | Out-Null
}

Step "Copy hospital_server.exe to $InstallDir" { Copy-Item $exeSource $exeTarget -Force }

# 1.26.0: the browser version. The server hands it out from web\ next to
# the exe: staff open the server's address in Chrome or Edge.
$webSource = Join-Path $here 'web'
if (Test-Path (Join-Path $webSource 'index.html')) {
  $webTarget = Join-Path $InstallDir 'web'
  Step "Copy the browser version to $webTarget" {
    if (Test-Path $webTarget) { Remove-Item $webTarget -Recurse -Force }
    Copy-Item $webSource $webTarget -Recurse
  }
}

$existing = Join-Path $DataDir 'hospital.db'
if (Test-Path $existing) { Write-Host "   Existing database kept: $existing" -ForegroundColor Green }
else { Write-Host "   No database yet in $DataDir - a new one (admin / admin123) is created on first start." }

$shownArgs = if ($CertPassword) { $argLine.Replace($CertPassword, '****') } else { $argLine }
Step "Register scheduled task '$TaskName' (at startup, SYSTEM, auto-restart): $exeTarget $shownArgs" {
  $action = New-ScheduledTaskAction -Execute $exeTarget -Argument $argLine -WorkingDirectory $DataDir
  $trigger = New-ScheduledTaskTrigger -AtStartup
  $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
  $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -StartWhenAvailable -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
  Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal `
    -Settings $settings -Description 'Hospital Patient Flow backend server (LAN).' -Force | Out-Null
}

Step "Allow inbound TCP $Port on Private/Domain networks (firewall rule '$RuleName')" {
  Get-NetFirewallRule -DisplayName 'Patient Flow Server (TCP *' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
  New-NetFirewallRule -DisplayName $RuleName -Direction Inbound -Protocol TCP -LocalPort $Port `
    -Action Allow -Profile Private, Domain -Program $exeTarget | Out-Null
}

Step "Start the server" { Start-ScheduledTask -TaskName $TaskName }

if (-not $DryRun) {
  Start-Sleep -Seconds 3
  $scheme = if ($CertFile) { 'https' } else { 'http' }
  $listening = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue
  if ($listening) { Write-Host "`nServer is running." -ForegroundColor Green }
  else { Write-Warning "The server is not listening on port $Port yet. Check Task Scheduler > '$TaskName'." }
  Write-Host "Use one of these addresses in the app's 'Server address' box:"
  Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } |
    ForEach-Object { Write-Host "   ${scheme}://$($_.IPAddress):$Port" }
  $logs = if ($LogDir) { $LogDir } else { Join-Path $DataDir 'logs' }
  Write-Host "Server logs: $logs\server.log   Health check: ${scheme}://<address>:$Port/api/health"
  Write-Host "`nIMPORTANT: Windows must treat the hospital network as 'Private' (Settings > Network)."
}
