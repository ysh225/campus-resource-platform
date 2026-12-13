param(
  [string[]]$Sessions = @(),
  [string]$Root,
  [string]$StatePath,
  [string]$ExpectedRunId
)

. (Join-Path $PSScriptRoot "common.ps1")

$root = if ($Root) { (Resolve-Path $Root).Path } else { Find-CampusRoot }
$statePath = if ($StatePath) {
  [IO.Path]::GetFullPath($StatePath)
} else {
  Get-CampusDefaultStatePath -Root $root
}
$runLock = $null
$exitCode = 0
try {
  $normalizedExpectedRunId = $null
  if (-not [string]::IsNullOrWhiteSpace($ExpectedRunId)) {
    $parsedExpectedRunId = [guid]::Empty
    if (-not [guid]::TryParse($ExpectedRunId, [ref]$parsedExpectedRunId)) {
      throw "Invalid verification run identifier."
    }
    $normalizedExpectedRunId = $parsedExpectedRunId.ToString("N")
  }
  $runLock = Enter-CampusRunLock -Root $root
  $state = Read-CampusEffectiveRunState -StatePath $statePath -ExpectedRepoRoot $root
  if (-not $state) {
    Write-Output "state_present=false"
  } else {
    if ($normalizedExpectedRunId -and [string]$state.runId -cne $normalizedExpectedRunId) {
      throw "Verification state belongs to another run."
    }
    $cleanup = Invoke-CampusStateCleanup -StatePath $statePath -State $state
    if (-not $cleanup.Succeeded) {
      throw "Cleanup could not verify every owned process. The state or recovery record was preserved."
    }
    foreach ($item in @($cleanup.Stopped)) {
      $label = if ($item.Record) { [string]$item.Record.name } else { "descendant" }
      Write-Output "stopped=$label pid=$($item.Identity.pid)"
    }
    Write-Output "removed_state=$statePath"
  }

  foreach ($session in $Sessions) {
    if (-not [string]::IsNullOrWhiteSpace($session)) {
      if ($session -cnotmatch '\A[A-Za-z0-9._-]+\z') {
        throw "Invalid Playwright session identifier."
      }
      $playwrightCli = (Get-Command playwright-cli.cmd -CommandType Application -ErrorAction Stop).Source
      $systemRoot = [Environment]::GetEnvironmentVariable("SystemRoot", "Process")
      $cmdExe = Join-Path $systemRoot "System32\cmd.exe"
      $pwEnv = New-CampusSystemEnvironment -ExecutablePath $playwrightCli
      $nodeCmd = Get-Command node.exe -CommandType Application -ErrorAction SilentlyContinue
      if ($nodeCmd) {
        $pwEnv["PATH"] = "$(Split-Path -Parent $nodeCmd.Source);$($pwEnv["PATH"])"
      }
      $closeArgs = "/d /c " + (ConvertTo-WindowsCommandLineArgument $playwrightCli) + " -s=$session close"
      $closeResult = Invoke-IsolatedProcess -FileName $cmdExe -Arguments $closeArgs `
        -WorkingDirectory $root -Environment $pwEnv -TimeoutSeconds 15
      if ($closeResult.ExitCode -ne 0) {
        throw "Failed to close Playwright session."
      }
      Start-Sleep -Milliseconds 250
      Write-Output "closed_session=$session"
    }
  }
  Write-Output "evidence_preserved=true"
} catch {
  [Console]::Error.WriteLine($_.Exception.Message)
  $exitCode = 1
} finally {
  if ($runLock) {
    Exit-CampusRunLock -Lock $runLock
  }
}
exit $exitCode
