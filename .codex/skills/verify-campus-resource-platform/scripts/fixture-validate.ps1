[CmdletBinding()]
param(
  [string]$Root,
  [Parameter(Mandatory = $true)]
  [string]$StatePath,
  [switch]$CheckHttp
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "fixtures.ps1")

$exitCode = 0
try {
  $root = if ($Root) { (Resolve-Path $Root).Path } else { Find-CampusRoot }
  $validation = Invoke-CampusFixtureValidate -Root $root -StatePath $StatePath
  $context = Get-CampusFixtureContext -Root $root -StatePath $StatePath
  $http = $null
  if ($CheckHttp) {
    $http = Invoke-CampusFixtureHttpProbe -Context $context
  }
  [ordered]@{
    valid = $true
    runId = $validation.Manifest.runId
    lifecycle = $validation.Manifest.lifecycle
    accountCount = [int]$validation.Database.accountCount
    roomId = $validation.Manifest.room.id
    httpChecked = [bool]$CheckHttp
    http = $http
  } | ConvertTo-Json -Depth 8
} catch {
  [Console]::Error.WriteLine($_.Exception.Message)
  $exitCode = 1
}
exit $exitCode
