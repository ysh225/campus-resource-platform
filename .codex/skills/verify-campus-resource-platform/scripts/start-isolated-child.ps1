$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "common.ps1")

$fileName = $env:CAMPUS_CHILD_EXE
$arguments = $env:CAMPUS_CHILD_ARGUMENTS
$workingDirectory = $env:CAMPUS_CHILD_WORKDIR
$outputPath = $env:CAMPUS_CHILD_OUT
$errorPath = $env:CAMPUS_CHILD_ERR
$identityPath = $env:CAMPUS_CHILD_IDENTITY
$runId = $env:CAMPUS_CHILD_RUN_ID
$repoRoot = $env:CAMPUS_CHILD_REPO_ROOT
$preIdentityDelayText = $env:CAMPUS_CHILD_PRE_IDENTITY_DELAY_MS
$postStartDelayText = $env:CAMPUS_CHILD_POST_START_DELAY_MS

foreach ($name in @(
  "CAMPUS_CHILD_EXE",
  "CAMPUS_CHILD_ARGUMENTS",
  "CAMPUS_CHILD_WORKDIR",
  "CAMPUS_CHILD_OUT",
  "CAMPUS_CHILD_ERR",
  "CAMPUS_CHILD_IDENTITY",
  "CAMPUS_CHILD_RUN_ID",
  "CAMPUS_CHILD_REPO_ROOT",
  "CAMPUS_CHILD_PRE_IDENTITY_DELAY_MS",
  "CAMPUS_CHILD_POST_START_DELAY_MS"
)) {
  Remove-Item -Path ("Env:" + $name) -ErrorAction SilentlyContinue
}

if ([string]::IsNullOrWhiteSpace($fileName) -or
    -not (Test-Path -LiteralPath $fileName -PathType Leaf) -or
    [string]::IsNullOrWhiteSpace($workingDirectory) -or
    [string]::IsNullOrWhiteSpace($outputPath) -or
    [string]::IsNullOrWhiteSpace($errorPath) -or
    [string]::IsNullOrWhiteSpace($identityPath)) {
  throw "Invalid isolated child launch metadata."
}

$preIdentityDelay = 0
if (-not [string]::IsNullOrWhiteSpace($preIdentityDelayText)) {
  if (-not [int]::TryParse($preIdentityDelayText, [ref]$preIdentityDelay) -or
      $preIdentityDelay -lt 0 -or $preIdentityDelay -gt 60000) {
    throw "Invalid isolated child launch metadata."
  }
}

$postStartDelay = 0
if (-not [string]::IsNullOrWhiteSpace($postStartDelayText)) {
  if (-not [int]::TryParse($postStartDelayText, [ref]$postStartDelay) -or
      $postStartDelay -lt 0 -or $postStartDelay -gt 60000) {
    throw "Invalid isolated child launch metadata."
  }
}

$launch = $null
$identity = $null
try {
  $launch = [CampusProcessOwnership]::StartSuspended(
    $fileName,
    $arguments,
    $workingDirectory,
    $outputPath,
    $errorPath,
    $runId
  )
  [CampusProcessOwnership]::Resume($launch)
  if ($preIdentityDelay -gt 0) {
    Start-Sleep -Milliseconds $preIdentityDelay
  }
  $entry = [CampusProcessOwnership]::GetLaunchIdentity($launch)
  $identity = Assert-ProcessIdentity -Identity ([pscustomobject]@{
    pid = $entry.Pid
    startTimeUtc = $entry.StartTimeUtc
    processName = $entry.ProcessName
    executablePath = $entry.ExecutablePath
    ownershipMarker = $launch.OwnershipMarker
  })
  Write-ProcessIdentityFile -Path $identityPath -Identity $identity
  if (-not [string]::IsNullOrWhiteSpace($runId) -and
      -not [string]::IsNullOrWhiteSpace($repoRoot)) {
    $handoffPath = Join-Path (Split-Path -Parent $outputPath) ("handoff-$runId-$($identity.pid).json")
    Write-CampusHandoffRecord -Path $handoffPath -RepoRoot $repoRoot `
      -RunId $runId -Identity $identity
  }
  if ($postStartDelay -gt 0) {
    Start-Sleep -Milliseconds $postStartDelay
  }
  [CampusProcessOwnership]::CloseOwnershipHandle($launch)
  [CampusProcessOwnership]::ReleaseAndCloseJob($launch)
  [CampusProcessOwnership]::CloseProcessHandle($launch)
  Write-Output ($identity | ConvertTo-Json -Compress)
} catch {
  $childFailure = $_.Exception.Message
  if ($launch) {
    try { [CampusProcessOwnership]::Abort($launch) } catch { }
  }
  if ($childFailure -ceq "Isolated child exited before identity verification.") {
    throw $childFailure
  }
  throw "Isolated child launch failed after process creation."
}
