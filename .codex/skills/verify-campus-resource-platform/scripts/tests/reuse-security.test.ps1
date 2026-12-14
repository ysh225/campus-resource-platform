$ErrorActionPreference = "Stop"
. (Join-Path (Split-Path -Parent $PSScriptRoot) "common.ps1")

$script:passed = 0
function Pass([string]$id) {
  $script:passed++
  Write-Output "PASS $id"
}

function Expect-Rejected([scriptblock]$action, [string]$expected, [string]$id) {
  $rejected = $false
  try {
    & $action | Out-Null
  } catch {
    $rejected = $true
    if ($_.Exception.Message -cne $expected) {
      throw "$id returned an unsafe error"
    }
  }
  if (-not $rejected) {
    throw "$id expected rejection"
  }
  Pass $id
}

$state = [ordered]@{
  isolated = $false
  reuseBackend = $true
  services = @()
}
$before = $state | ConvertTo-Json -Compress
$httpReady = $true
Expect-Rejected {
  if ($httpReady) {
    Assert-BackendReuseDisabled
  }
} "ReuseCurrent is disabled until trusted service identity verification is implemented." "D-REUSE-HTTP200"
$after = $state | ConvertTo-Json -Compress
if ($before -cne $after) {
  throw "D-REUSE-STATE failed"
}
Pass "D-REUSE-STATE"

Expect-Rejected {
  Assert-BackendPortsAvailable -Listeners @(
    [pscustomobject]@{ LocalPort = 8092 }
  ) -Ports @(8091, 8092, 8093, 8094, 18171)
} "A verification backend port is already occupied." "D-PORT-OCCUPIED"

Assert-BackendPortsAvailable -Listeners @() -Ports @(8091, 8092, 8093, 8094, 18171)
Pass "D-PORT-FREE"

$launchText = Get-Content -Raw -Encoding utf8 (Join-Path (Split-Path -Parent $PSScriptRoot) "launch.ps1")
$reuseIndex = $launchText.IndexOf("Assert-BackendReuseDisabled", [System.StringComparison]::Ordinal)
$writeIndex = $launchText.IndexOf("Assert-DatabaseWriteAuthorization", [System.StringComparison]::Ordinal)
$startIndex = $launchText.IndexOf("start-backend.ps1", [System.StringComparison]::Ordinal)
$vitePortIndex = $launchText.IndexOf("Assert-VitePortAvailable", [System.StringComparison]::Ordinal)
$stateDirectoryIndex = $launchText.IndexOf("New-Item -ItemType Directory", [System.StringComparison]::Ordinal)
if ($reuseIndex -lt 0 -or $writeIndex -le $reuseIndex -or $startIndex -le $writeIndex -or
    $vitePortIndex -lt 0 -or $vitePortIndex -gt $startIndex -or
    ($stateDirectoryIndex -ge 0 -and $stateDirectoryIndex -lt $vitePortIndex)) {
  throw "D-REUSE-ORDER failed"
}
Pass "D-REUSE-ORDER"

if ($launchText.IndexOf("Stop-Process", [System.StringComparison]::OrdinalIgnoreCase) -ge 0 -or
    $launchText.IndexOf("taskkill", [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
  throw "D-NO-KILL failed"
}
Pass "D-NO-KILL"

if ($launchText.IndexOf("-AllowDatabaseWrites:`$AllowDatabaseWrites", [System.StringComparison]::Ordinal) -lt 0) {
  throw "D-WRITE-AUTH failed"
}
Pass "D-WRITE-AUTH"

if ($launchText.IndexOf("reuseEligible = `$true", [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
  throw "D-REUSE-NOT-ELIGIBLE failed"
}
Pass "D-REUSE-NOT-ELIGIBLE"

Write-Output "SUMMARY passed=$($script:passed) failed=0"
