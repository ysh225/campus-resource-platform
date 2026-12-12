$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "common.ps1")

$fileName = $env:CAMPUS_CHILD_EXE
$arguments = $env:CAMPUS_CHILD_ARGUMENTS
$workingDirectory = $env:CAMPUS_CHILD_WORKDIR
$outputPath = $env:CAMPUS_CHILD_OUT
$errorPath = $env:CAMPUS_CHILD_ERR
$identityPath = $env:CAMPUS_CHILD_IDENTITY
$postStartDelayText = $env:CAMPUS_CHILD_POST_START_DELAY_MS

foreach ($name in @(
  "CAMPUS_CHILD_EXE",
  "CAMPUS_CHILD_ARGUMENTS",
  "CAMPUS_CHILD_WORKDIR",
  "CAMPUS_CHILD_OUT",
  "CAMPUS_CHILD_ERR",
  "CAMPUS_CHILD_IDENTITY",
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

$postStartDelay = 0
if (-not [string]::IsNullOrWhiteSpace($postStartDelayText)) {
  if (-not [int]::TryParse($postStartDelayText, [ref]$postStartDelay) -or
      $postStartDelay -lt 0 -or $postStartDelay -gt 60000) {
    throw "Invalid isolated child launch metadata."
  }
}

$startParameters = @{
  FilePath = $fileName
  WorkingDirectory = $workingDirectory
  WindowStyle = "Hidden"
  RedirectStandardOutput = $outputPath
  RedirectStandardError = $errorPath
  PassThru = $true
}
if (-not [string]::IsNullOrEmpty($arguments)) {
  $startParameters.ArgumentList = $arguments
}

$process = Start-Process @startParameters
if (-not $process) {
  throw "Isolated child process did not start."
}
$identity = $null
try {
  $process.Refresh()
  if ($process.HasExited) {
    throw "Isolated child exited before identity verification."
  }
  $identity = New-ProcessIdentity -Process $process
  Write-ProcessIdentityFile -Path $identityPath -Identity $identity
  Write-Output ($identity | ConvertTo-Json -Compress)
  if ($postStartDelay -gt 0) {
    Start-Sleep -Milliseconds $postStartDelay
  }
} catch {
  $childFailure = $_.Exception.Message
  if ($identity) {
    try { Stop-VerifiedProcessIdentity -Identity $identity | Out-Null } catch { }
  }
  if ($childFailure -ceq "Isolated child exited before identity verification.") {
    throw $childFailure
  }
  throw "Isolated child launch failed after process creation."
} finally {
  $process.Dispose()
}
