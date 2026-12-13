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
  $manifest = Invoke-CampusFixturePrepare -Root $root -StatePath $StatePath `
    -AllowDatabaseWrites:$AllowDatabaseWrites
  [ordered]@{
    prepared = $true
    runId = $manifest.runId
    lifecycle = $manifest.lifecycle
    manifest = Get-CampusFixtureManifestPath -StatePath $StatePath
    roomId = $manifest.room.id
    accountCount = @($manifest.accounts).Count
  } | ConvertTo-Json -Depth 4
} catch {
  [Console]::Error.WriteLine($_.Exception.Message)
  $exitCode = 1
}
exit $exitCode
