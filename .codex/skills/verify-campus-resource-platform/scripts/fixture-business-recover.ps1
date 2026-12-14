[CmdletBinding()]
param(
  [string]$Root,
  [Parameter(Mandatory = $true)]
  [string]$StatePath
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "business-fixtures.ps1")

$exitCode = 0
try {
  $root = if ($Root) { (Resolve-Path $Root).Path } else { Find-CampusRoot }
  Invoke-CampusBusinessRecovery -Root $root -StatePath $StatePath | ConvertTo-Json -Depth 5
} catch {
  [Console]::Error.WriteLine($_.Exception.Message)
  $exitCode = 1
}
exit $exitCode
