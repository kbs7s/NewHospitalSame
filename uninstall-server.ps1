<#
.SYNOPSIS
  Stops and removes the Patient Flow server's scheduled task and firewall
  rule. The program folder is left in place and the DATA FOLDER IS NEVER
  DELETED (hospital.db and backups stay where they are).
    .\uninstall-server.ps1            # remove
    .\uninstall-server.ps1 -DryRun    # show what would happen
#>
[CmdletBinding()]
param([switch]$DryRun)
$ErrorActionPreference = 'Stop'
$TaskName = 'Patient Flow Server'

function Step($text, [scriptblock]$action) {
  if ($DryRun) { Write-Host "[dry run] $text" -ForegroundColor Cyan } else { Write-Host "-> $text"; & $action }
}

Step "Stop and remove scheduled task '$TaskName'" {
  if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
  }
}
Step "Remove firewall rule(s) 'Patient Flow Server (TCP ...)'" {
  Get-NetFirewallRule -DisplayName 'Patient Flow Server (TCP *' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
}
Write-Host "Done. Your data folder (hospital.db and backups) was not touched."
