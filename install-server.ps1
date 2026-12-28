<#
.SYNOPSIS
  Installs the Patient Flow server on this PC so it starts automatically
  with Windows and keeps running. Staff then open the server's address in
  Chrome or Edge: the server hands out the browser version itself.

.DESCRIPTION
  - Asks for administrator rights by itself when it does not have them.
  - Copies hospital_server.exe and the browser version (web\ folder) to
    -InstallDir (default C:\PatientFlowServer).
  - Keeps the database in -DataDir (default <InstallDir>\data). If a
    hospital.db is already there it is used as-is; it is NEVER replaced
    or deleted by this script.
  - Locks the program, data, log and backup folders so that only
    Administrators and the server itself (SYSTEM) can open them. Other
    Windows users of this PC can no longer read hospital.db or replace
    the server program.
  - Registers a Windows Scheduled Task "Patient Flow Server" that starts
    at boot (before anyone signs in), runs as SYSTEM, has no time limit
    and restarts automatically if the server stops.
  - Adds an inbound firewall rule for the port on Private and Domain
    networks only (never Public), so PCs on the hospital network can
    connect.
  - Starts the server now.

  Double-click Install.cmd, or from PowerShell:
    .\install-server.ps1
    .\install-server.ps1 -Port 8080 -BackupDir "E:\Hospital Backups"
    .\install-server.ps1 -LogDir D:\PatientFlowLogs   # logs elsewhere (default <DataDir>\logs)
    .\install-server.ps1 -CertFile C:\PatientFlowServer\server.pfx
                                      # HTTPS; asks for the certificate password
    .\install-server.ps1 -DryRun      # show what would happen, change nothing

  Re-running it updates the exe, the browser version and settings in place.
#>
[CmdletBinding()]
param(
  [string]$InstallDir = 'C:\PatientFlowServer',
  [string]$DataDir,
  [int]$Port = 8080,
  # 1.33.0: automatic HTTPS with the hospital's own certificate (0 = off).
  # Not used together with -CertFile.
  [int]$HttpsPort = 8443,
  [string]$BackupDir,
  [int]$BackupHours = 24,
  [int]$BackupKeep = 30,
  # Log files (server.log + 4 older, ~5 MB each). Default: <DataDir>\logs.
  [string]$LogDir,
  # Optional HTTPS: a .pfx from make-selfsigned-cert.ps1, or a PEM
  # certificate + -KeyFile. For a .pfx the password is asked for (hidden)
  # when -CertPassword is not given, so it never has to be typed on a
  # command line.
  [string]$CertFile,
  [string]$KeyFile,
  [string]$CertPassword,
  [switch]$DryRun,
  # Used when the script restarts itself as administrator: keeps the
  # window open at the end so the result can be read.
  [switch]$PauseAtEnd
)

$ErrorActionPreference = 'Stop'
$TaskName = 'Patient Flow Server'
$RuleName = "Patient Flow Server (TCP $Port)"

# One command-line argument, quoted the way Windows programs read them
# (CommandLineToArgvW), so paths with spaces and passwords with " or \
# reach PowerShell and the server unchanged.
function Quote-Arg([string]$s) {
  if ($s -ne '' -and $s -notmatch '[\s"]') { return $s }
  $s = $s -replace '(\\*)"', '$1$1\"'
  $s = $s -replace '(\\+)$', '$1$1'
  return '"' + $s + '"'
}

function Test-Admin {
  ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).
    IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# ---- Not administrator: start again as administrator, same options ----
if (-not $DryRun -and -not (Test-Admin)) {
  $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Quote-Arg $PSCommandPath))
  foreach ($kv in $PSBoundParameters.GetEnumerator()) {
    if ($kv.Value -is [switch]) { if ($kv.Value.IsPresent) { $argList += "-$($kv.Key)" } }
    else { $argList += "-$($kv.Key)"; $argList += (Quote-Arg ([string]$kv.Value)) }
  }
  if (-not $PauseAtEnd) { $argList += '-PauseAtEnd' }
  Write-Host 'Asking for administrator rights; the installation continues in the new window.'
  try { Start-Process powershell.exe -Verb RunAs -ArgumentList ($argList -join ' ') }
  catch { Write-Warning 'Administrator rights were not given. Nothing was installed.' }
  return
}

function Step($text, [scriptblock]$action) {
  if ($DryRun) { Write-Host "[dry run] $text" -ForegroundColor Cyan }
  else { Write-Host "-> $text"; & $action }
}

# Only Administrators and SYSTEM may open the folder and everything in it.
# Well-known SIDs, so this works on Arabic and English Windows alike.
function Protect-Folder([string]$path) {
  $full = [IO.Path]::GetFullPath($path)
  if ([IO.Path]::GetPathRoot($full).TrimEnd('\') -eq $full.TrimEnd('\')) {
    Write-Warning "$full is a whole drive; its permissions were left as they are. Use a folder on it instead (for example E:\HospitalBackups)."
    return
  }
  # icacls reports on stderr; with 'Stop' Windows PowerShell 5.1 would treat
  # that text as a fatal error, so read it as plain output here.
  $ErrorActionPreference = 'Continue'
  # Drop any extra permissions inside, then keep only Administrators + SYSTEM.
  $null = & icacls.exe $full /reset /T /C /Q 2>&1
  $out = & icacls.exe $full /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' /C /Q 2>&1
  if ($LASTEXITCODE -ne 0) {
    Write-Warning "Could not restrict access to $full ($out). A USB drive formatted as FAT32/exFAT cannot hold permissions: keep it locked away."
  }
}

function Main {
  if (-not $DataDir) { $script:DataDir = Join-Path $InstallDir 'data' }
  $here = $PSScriptRoot
  # 1.34.0: the program is in bin\ with its own SQLite in lib\ (packages
  # before 1.34 had hospital_server.exe next to this script).
  $bundled = Test-Path (Join-Path $here 'bin\hospital_server.exe')
  $exeSource = if ($bundled) { Join-Path $here 'bin\hospital_server.exe' } else { Join-Path $here 'hospital_server.exe' }
  $exeTarget = if ($bundled) { Join-Path $InstallDir 'bin\hospital_server.exe' } else { Join-Path $InstallDir 'hospital_server.exe' }

  if (-not (Test-Path $exeSource)) { throw "hospital_server.exe not found in this folder or its bin\ folder ($here)." }
  if ($Port -lt 1 -or $Port -gt 65535) { throw "Invalid port $Port" }

  # HTTPS: ask for the .pfx password here (hidden) instead of on a command line.
  $password = $CertPassword
  if ($CertFile) {
    if (-not (Test-Path $CertFile)) { throw "Certificate not found: $CertFile" }
    if (-not $KeyFile -and -not $password -and -not $DryRun) {
      $secure = Read-Host -AsSecureString 'Password of the certificate file'
      $password = [Runtime.InteropServices.Marshal]::PtrToStringBSTR(
        [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure))
    }
  }

  # Server arguments (hospital_server.exe --help). They are stored in the
  # scheduled task, which only Administrators can read.
  $serverArgs = @('--port', $Port, '--db', (Quote-Arg (Join-Path $DataDir 'hospital.db')),
                  '--backup-hours', $BackupHours, '--backup-keep', $BackupKeep)
  if ($BackupDir) { $serverArgs += @('--backup-dir', (Quote-Arg $BackupDir)) }
  if ($LogDir) { $serverArgs += @('--log-dir', (Quote-Arg $LogDir)) }
  if ($CertFile -or $HttpsPort -le 0) { $HttpsPort = 0 }
  $serverArgs += @('--https-port', $HttpsPort)
  if ($CertFile) {
    $serverArgs += @('--cert', (Quote-Arg $CertFile))
    if ($KeyFile) { $serverArgs += @('--key', (Quote-Arg $KeyFile)) }
    if ($password) { $serverArgs += @('--cert-password', (Quote-Arg $password)) }
  }
  $argLine = $serverArgs -join ' '
  $shownArgs = if ($password) { $argLine.Replace((Quote-Arg $password), '****') } else { $argLine }

  Step "Stop the running server (if any)" {
    if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
      Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
      Start-Sleep -Seconds 2
    }
    Get-Process hospital_server -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$InstallDir*" } |
      Stop-Process -Force -ErrorAction SilentlyContinue
  }

  $folders = @($InstallDir, $DataDir)
  if ($LogDir) { $folders += $LogDir }
  if ($BackupDir) { $folders += $BackupDir }
  Step "Create $($folders -join ', ')" {
    New-Item -ItemType Directory -Force -Path $folders | Out-Null
  }

  # Patient records live here: other Windows users of this PC must not be
  # able to read the database or swap the program that runs as SYSTEM.
  Step "Allow only Administrators and SYSTEM into $($folders -join ', ')" {
    foreach ($f in $folders) { Protect-Folder $f }
  }

  if ($bundled) {
    Step "Copy the program (bin\) and its SQLite (lib\) to $InstallDir" {
      foreach ($d in 'bin', 'lib') {
        $t = Join-Path $InstallDir $d
        if (Test-Path $t) { Remove-Item $t -Recurse -Force }
        Copy-Item (Join-Path $here $d) $t -Recurse
      }
      # The old single-file program of earlier versions.
      Remove-Item (Join-Path $InstallDir 'hospital_server.exe') -Force -ErrorAction SilentlyContinue
    }
  } else {
    Step "Copy hospital_server.exe to $InstallDir" { Copy-Item $exeSource $exeTarget -Force }
  }

  # The browser version. The server hands it out from web\ next to the exe:
  # staff open the server's address in Chrome or Edge.
  $webSource = Join-Path $here 'web'
  if (-not (Test-Path (Join-Path $webSource 'index.html'))) { throw "The web folder (browser version) is missing next to this script ($here)." }
  $webTarget = Join-Path $InstallDir 'web'
  Step "Copy the browser version to $webTarget" {
    if (Test-Path $webTarget) { Remove-Item $webTarget -Recurse -Force }
    Copy-Item $webSource $webTarget -Recurse
  }

  $existing = Join-Path $DataDir 'hospital.db'
  if (Test-Path $existing) { Write-Host "   Existing database kept: $existing" -ForegroundColor Green }
  else { Write-Host "   No database yet in $DataDir - a new one is created on first start with the maintenance account (maintenance / admin123)." }

  Step "Register scheduled task '$TaskName' (at startup, SYSTEM, auto-restart): $exeTarget $shownArgs" {
    $action = New-ScheduledTaskAction -Execute $exeTarget -Argument $argLine -WorkingDirectory $DataDir
    $trigger = New-ScheduledTaskTrigger -AtStartup
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
      -StartWhenAvailable -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) `
      -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal `
      -Settings $settings -Description 'Hospital Patient Flow server and browser version (LAN).' -Force | Out-Null
  }

  $ports = @($Port) + @(if ($HttpsPort -gt 0) { $HttpsPort })
  Step "Allow inbound TCP $($ports -join ', ') on Private/Domain networks (firewall rule '$RuleName')" {
    Get-NetFirewallRule -DisplayName 'Patient Flow Server (TCP *' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    New-NetFirewallRule -DisplayName $RuleName -Direction Inbound -Protocol TCP -LocalPort $ports `
      -Action Allow -Profile Private, Domain -Program $exeTarget | Out-Null
  }

  Step "Start the server" { Start-ScheduledTask -TaskName $TaskName }

  if (-not $DryRun) {
    Start-Sleep -Seconds 3
    $scheme = if ($CertFile) { 'https' } else { 'http' }
    $listening = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue
    if ($listening) { Write-Host "`nServer is running." -ForegroundColor Green }
    else { Write-Warning "The server is not listening on port $Port yet. Check Task Scheduler > '$TaskName'." }
    Write-Host "Open one of these addresses in Chrome or Edge on any PC of the hospital network:"
    Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } |
      ForEach-Object { Write-Host "   ${scheme}://$($_.IPAddress):$Port" }
    if ($HttpsPort -gt 0) {
      # The server makes the hospital certificate on its first start; this
      # PC trusts it now (the other devices once each: /secure.html).
      $ca = Join-Path $DataDir 'keys\tls\ca.crt'
      for ($i = 0; $i -lt 30 -and -not (Test-Path $ca); $i++) { Start-Sleep -Seconds 1 }
      if (Test-Path $ca) {
        Import-Certificate -FilePath $ca -CertStoreLocation 'Cert:\LocalMachine\Root' | Out-Null
        Write-Host "This PC now trusts the hospital certificate ($ca)." -ForegroundColor Green
        Write-Host "Secure addresses (each other device trusts the certificate once: open http://<address>:$Port/secure.html):"
        Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } |
          ForEach-Object { Write-Host "   https://$($_.IPAddress):$HttpsPort" }
      } else { Write-Warning "The hospital certificate was not made yet ($ca). Check $DataDir\logs\server.log." }
    }
    $logs = if ($LogDir) { $LogDir } else { Join-Path $DataDir 'logs' }
    Write-Host "Server logs: $logs\server.log   Health check: ${scheme}://<address>:$Port/api/health"
    Write-Host "`nIMPORTANT: Windows must treat the hospital network as 'Private' (Settings > Network)."
  }
}

try { Main }
catch { Write-Host "`nInstallation failed: $($_.Exception.Message)" -ForegroundColor Red; $failed = $true }
finally { if ($PauseAtEnd) { Read-Host 'Press Enter to close this window' | Out-Null } }
if ($failed) { exit 1 }
