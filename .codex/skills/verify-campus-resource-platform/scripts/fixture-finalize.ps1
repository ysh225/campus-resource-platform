[CmdletBinding()]
param(
  [string]$Root,
  [Parameter(Mandatory = $true)]
  [string]$StatePath,
  [switch]$AllowDatabaseWrites
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "fixtures.ps1")

$exitCode = 0
try {
  $root = if ($Root) { (Resolve-Path $Root).Path } else { Find-CampusRoot }
  $result = Invoke-CampusFixtureFinalize -Root $root -StatePath $StatePath `
    -AllowDatabaseWrites:$AllowDatabaseWrites
  [ordered]@{
    finalized = $result.finalized
    runId = $result.runId
    retainedAudit = $result.retainedAudit
  } | ConvertTo-Json -Depth 4
} catch {
  [Console]::Error.WriteLine($_.Exception.Message)
  $exitCode = 1
}
exit $exitCode
