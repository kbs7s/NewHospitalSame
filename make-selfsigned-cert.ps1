<#
.SYNOPSIS
  Makes a self-signed HTTPS certificate (server.pfx) for the Patient Flow
  server, valid for this PC's name and its LAN IP addresses.

.DESCRIPTION
  Uses Windows' own New-SelfSignedCertificate (no extra software). The
  certificate is created in your personal certificate store, exported to
  a password-protected .pfx, and then removed from the store again.

  Next to the .pfx it also saves server.cer: the PUBLIC part only (no
  key, no password), to hand to the hospital's PCs so their browsers
  trust the server without a warning (see REMOTE_ACCESS.md).

  Then install/restart the server with it (the password is asked for):
    .\install-server.ps1 -CertFile C:\PatientFlowServer\server.pfx

  The server prints the certificate's fingerprint when it starts; it is
  the same as the one shown below and in the browser's certificate viewer.

  Example:
    .\make-selfsigned-cert.ps1 -Out C:\PatientFlowServer\server.pfx
#>
[CmdletBinding()]
param(
  [string]$Out = (Join-Path (Get-Location) 'server.pfx'),
  [int]$Years = 5,
  [string[]]$ExtraNames = @()
)
$ErrorActionPreference = 'Stop'

$ips = Get-NetIPAddress -AddressFamily IPv4 |
  Where-Object { $_.IPAddress -notlike '169.254.*' } | Select-Object -ExpandProperty IPAddress
$names = @($env:COMPUTERNAME, 'localhost') + $ExtraNames
# Subject Alternative Names: DNS names and IP addresses devices may use.
$san = (($names | ForEach-Object { "DNS=$_" }) + ($ips | ForEach-Object { "IPAddress=$_" })) -join '&'

$password = Read-Host -AsSecureString 'Choose a password for the certificate file'
$cert = New-SelfSignedCertificate -Subject "CN=Patient Flow Server ($env:COMPUTERNAME)" `
  -TextExtension @("2.5.29.17={text}$san") -KeyAlgorithm RSA -KeyLength 2048 `
  -KeyExportPolicy Exportable -NotAfter (Get-Date).AddYears($Years) `
  -CertStoreLocation 'Cert:\CurrentUser\My'
$cer = [IO.Path]::ChangeExtension($Out, '.cer')
try {
  Export-PfxCertificate -Cert $cert -FilePath $Out -Password $password | Out-Null
  Export-Certificate -Cert $cert -FilePath $cer | Out-Null
} finally {
  Remove-Item "Cert:\CurrentUser\My\$($cert.Thumbprint)" -ErrorAction SilentlyContinue
}

$sha = [System.Security.Cryptography.SHA256]::Create().ComputeHash($cert.RawData)
$fp = ($sha | ForEach-Object { $_.ToString('X2') }) -join ':'
Write-Host "Saved $Out (keep private) and $cer (for the PCs' browsers)" -ForegroundColor Green
Write-Host "Valid for: $($names -join ', '), $($ips -join ', ')"
Write-Host "Fingerprint (SHA-256): $fp"
Write-Host 'Keep the .pfx and its password safe (back them up with the database backups).'
