[CmdletBinding()]
param(
  [string]$Root,
  [Parameter(Mandatory = $true)]
  [string]$StatePath,
  [string]$ObservationsPath
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "business-fixtures.ps1")

$exitCode = 0
try {
  $root = if ($Root) { (Resolve-Path $Root).Path } else { Find-CampusRoot }
  $manifest = Invoke-CampusBusinessInventory -Root $root -StatePath $StatePath `
    -ObservationsPath $ObservationsPath
  [ordered]@{
    inventoried = $true
    runId = $manifest.runId
    manifest = Get-CampusBusinessManifestPath -StatePath $StatePath
    cleanupEligible = $manifest.cleanupEligible
    repairOrders = @($manifest.records.repairOrders).Count
    roomApplications = @($manifest.records.roomApplications).Count
    reservations = @($manifest.records.reservations).Count
    notifications = @($manifest.records.notifications).Count
    foreignReferences = @($manifest.foreignReferences).Count
  } | ConvertTo-Json -Depth 5
} catch {
  [Console]::Error.WriteLine($_.Exception.Message)
  $exitCode = 1
}
exit $exitCode
