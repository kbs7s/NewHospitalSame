<#
.SYNOPSIS
  Exports the old Shifaa writer program's letters to a JSON file that
  Patient Flow can import (Admin tools > Import old letters (Access)).

.DESCRIPTION
  READ-ONLY. Opens the Access data file (ShifaaData*.accdb) through the
  Access Database Engine (ACE OLE DB provider) in read-only mode and
  writes ONLY two tables:

    PDATA  the letters (medical reports, confirmations, other letters)
    DDATA  the sick-leave letters

  Nothing else in the file is read: not the user accounts table, not the
  sign-in log, not any other table. The .accdb file is never changed.

  Needs the free "Microsoft Access Database Engine" (ACE) 2010 or later,
  matching the bitness of PowerShell (64-bit Office/ACE: 64-bit
  PowerShell).

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File export_shifaa.ps1 `
      -Database "D:\old\ShifaaData.accdb" -Output "D:\old\shifaa_letters.json"
#>
param(
  [Parameter(Mandatory = $true)] [string] $Database,
  [Parameter(Mandatory = $true)] [string] $Output
)

$ErrorActionPreference = 'Stop'

# The only tables this tool may read, and the columns taken from each.
$tables = [ordered]@{
  'PDATA' = @('ID', 'IDNumber', 'IDDate', 'sendto', 'Subject', 'pname', 'Sumall', 'NUSER', 'Dname')
  'DDATA' = @('ID', 'IDNumber', 'IDDate', 'sendto', 'Subject', 'pname', 'Sumall', 'NUSER', 'InTime', 'OutTime',
              'dname', 'Peroid', 'Pworker', 'Location')
}

if (-not (Test-Path -LiteralPath $Database)) { throw "Database file not found: $Database" }
$full = (Resolve-Path -LiteralPath $Database).Path

function Open-Connection([string] $path) {
  foreach ($provider in @('Microsoft.ACE.OLEDB.16.0', 'Microsoft.ACE.OLEDB.12.0')) {
    # Mode=Read: the file is opened read-only, so nothing can be written to it.
    $c = New-Object System.Data.OleDb.OleDbConnection("Provider=$provider;Data Source=$path;Mode=Read;Persist Security Info=False;")
    try { $c.Open(); return $c } catch { $c.Dispose() }
  }
  throw 'Could not open the file. Install the Microsoft Access Database Engine (ACE) for this PowerShell (32/64-bit).'
}

function Convert-Value($v) {
  if ($v -is [System.DBNull] -or $null -eq $v) { return $null }
  if ($v -is [DateTime]) { return $v.ToString('yyyy-MM-ddTHH:mm:ss') }
  return $v
}

$connection = Open-Connection $full
try {
  $result = [ordered]@{
    format     = 'shifaa-letters-1'
    exportedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
  }
  foreach ($table in $tables.Keys) {
    $wanted = $tables[$table]
    # Only the columns that exist in this copy of the file (read from an
    # empty result: WHERE 1 = 0 returns no rows).
    $probe = $connection.CreateCommand()
    $probe.CommandText = "SELECT * FROM [$table] WHERE 1 = 0"
    $probeReader = $probe.ExecuteReader()
    $present = @(for ($i = 0; $i -lt $probeReader.FieldCount; $i++) { $probeReader.GetName($i) })
    $probeReader.Close()
    $columns = @($wanted | Where-Object { $present -contains $_ })
    if ($columns.Count -eq 0) { $result[$table] = @(); continue }
    $command = $connection.CreateCommand()
    $command.CommandText = 'SELECT ' + (($columns | ForEach-Object { "[$_]" }) -join ', ') + " FROM [$table]"
    $reader = $command.ExecuteReader()
    $rows = New-Object System.Collections.Generic.List[object]
    try {
      while ($reader.Read()) {
        $row = [ordered]@{}
        foreach ($c in $columns) { $row[$c] = Convert-Value $reader[$c] }
        $rows.Add($row)
      }
    } finally { $reader.Close() }
    $result[$table] = $rows
  }
} finally {
  $connection.Close()
}

$json = $result | ConvertTo-Json -Depth 4 -Compress
[System.IO.File]::WriteAllText($Output, $json, (New-Object System.Text.UTF8Encoding($false)))
Write-Host ("Exported {0} letters and {1} sick leaves to {2}" -f $result['PDATA'].Count, $result['DDATA'].Count, $Output)
