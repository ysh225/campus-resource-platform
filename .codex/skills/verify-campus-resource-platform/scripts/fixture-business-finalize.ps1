[CmdletBinding()]
param(
  [string]$Root,
  [Parameter(Mandatory = $true)]
  [string]$StatePath,
  [switch]$AllowDatabaseWrites,
  [switch]$AllowBusinessDataDeletion
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "business-fixtures.ps1")

$exitCode = 0
try {
  $root = if ($Root) { (Resolve-Path $Root).Path } else { Find-CampusRoot }
  $result = Invoke-CampusBusinessFinalize -Root $root -StatePath $StatePath `
    -AllowDatabaseWrites:$AllowDatabaseWrites `
    -AllowBusinessDataDeletion:$AllowBusinessDataDeletion
  [ordered]@{
    finalized = $result.finalized
    alreadyFinalized = $result.alreadyFinalized
    runId = $result.runId
    retainedAudit = $result.retainedAudit
  } | ConvertTo-Json -Depth 4
} catch {
  [Console]::Error.WriteLine($_.Exception.Message)
  $exitCode = 1
}
exit $exitCode
