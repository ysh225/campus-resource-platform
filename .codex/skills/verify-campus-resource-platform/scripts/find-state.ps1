[CmdletBinding()]
param(
  [string]$Root
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "common.ps1")

$root = if ($Root) { (Resolve-Path $Root).Path } else { Find-CampusRoot }
$statePath = Get-CampusDefaultStatePath -Root $root
if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) {
  throw "Verification state is missing."
}
Write-Output $statePath
