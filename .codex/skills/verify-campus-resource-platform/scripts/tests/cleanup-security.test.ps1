$ErrorActionPreference = "Stop"
. (Join-Path (Split-Path -Parent $PSScriptRoot) "common.ps1")

$script:passed = 0
function Pass([string]$id) {
  $script:passed++
  Write-Output "PASS $id"
}

function Assert-True([bool]$condition, [string]$id) {
  if (-not $condition) {
    throw "$id failed"
  }
}

function Wait-Until([scriptblock]$condition, [int]$milliseconds = 5000) {
  $deadline = [DateTime]::UtcNow.AddMilliseconds($milliseconds)
  while ([DateTime]::UtcNow -lt $deadline) {
    if (& $condition) { return $true }
    Start-Sleep -Milliseconds 100
  }
  return $false
}

function New-TestScript([string]$name, [string[]]$lines) {
  $path = Join-Path $script:testRoot $name
  [IO.File]::WriteAllLines($path, $lines, [Text.UTF8Encoding]::new($true))
  return $path
}

function Invoke-ScriptFile([string]$scriptPath, [string[]]$arguments, [string]$workingDirectory) {
  $stdout = Join-Path $script:testRoot ("stdout-" + [guid]::NewGuid().ToString("N") + ".log")
  $stderr = Join-Path $script:testRoot ("stderr-" + [guid]::NewGuid().ToString("N") + ".log")
  $parts = @("-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File",
    (ConvertTo-WindowsCommandLineArgument $scriptPath))
  foreach ($argument in $arguments) {
    $parts += ConvertTo-WindowsCommandLineArgument $argument
  }
  $process = Start-Process -FilePath $script:powerShell -ArgumentList ($parts -join " ") `
    -WorkingDirectory $workingDirectory -WindowStyle Hidden -RedirectStandardOutput $stdout `
    -RedirectStandardError $stderr -PassThru -Wait
  if (-not $process.WaitForExit(30000)) {
    try { $process.Kill() } catch { }
    throw "Script invocation timed out."
  }
  $process.WaitForExit()
  $process.Refresh()
  $result = [pscustomobject]@{
    ExitCode = [int]$process.ExitCode
    StdOut = if (Test-Path $stdout) { [string](Get-Content -Raw -Encoding utf8 $stdout) } else { "" }
    StdErr = if (Test-Path $stderr) { [string](Get-Content -Raw -Encoding utf8 $stderr) } else { "" }
  }
  $process.Dispose()
  return $result
}

function New-StateForProcesses([string]$root, [object[]]$identities, [string]$runId) {
  $state = if ([string]::IsNullOrWhiteSpace($runId)) {
    New-CampusRunState -Root $root -TargetDatabase ([pscustomobject]@{
      Host = "127.0.0.1"; Port = 5432; DatabaseName = "campus_smoke"
    })
  } else {
    New-CampusRunState -Root $root -TargetDatabase ([pscustomobject]@{
      Host = "127.0.0.1"; Port = 5432; DatabaseName = "campus_smoke"
    }) -RunId $runId
  }
  foreach ($identity in $identities) {
    $state.processes = @($state.processes) +
      (New-CampusRunProcessRecord -Identity $identity -Name "test" -Role "test" `
        -CommandLineMarker "cleanup-test runId=$($state.runId)")
  }
  return $state
}

function Start-SleepingProcess([string]$label, [string]$runId) {
  $lastFailure = $null
  foreach ($attempt in 1..2) {
    try {
      return Start-IsolatedDetachedProcess -FileName $script:powerShell `
        -Arguments ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + (ConvertTo-WindowsCommandLineArgument $script:childSleep)) `
        -WorkingDirectory $script:testRoot -Environment $script:baseEnvironment `
        -OutputPath (Join-Path $script:testRoot "$label.out.log") `
        -ErrorPath (Join-Path $script:testRoot "$label.err.log") `
        -RunId $runId
    } catch {
      $lastFailure = $_
      Write-Output "RETRY launch=$label attempt=$attempt"
      Start-Sleep -Milliseconds 500
    }
  }
  throw $lastFailure
}

function Start-ShortProcess([string]$label, [string]$runId) {
  return Start-IsolatedDetachedProcess -FileName $script:cmdExe `
    -Arguments "/d /c ping -n 4 127.0.0.1 >nul" -WorkingDirectory $script:testRoot `
    -Environment $script:cmdEnvironment `
    -OutputPath (Join-Path $script:testRoot "$label.out.log") `
    -ErrorPath (Join-Path $script:testRoot "$label.err.log") `
    -RunId $runId
}

$repoRoot = Find-CampusRoot
$scriptRoot = Split-Path -Parent $PSScriptRoot
$cleanupScript = Join-Path $scriptRoot "cleanup.ps1"
$script:powerShell = Join-Path $PSHOME "powershell.exe"
$script:cmdExe = Join-Path ([Environment]::GetEnvironmentVariable("SystemRoot", "Process")) "System32\cmd.exe"
$script:testRoot = Join-Path ([IO.Path]::GetTempPath()) ("campus-cleanup-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $script:testRoot | Out-Null
$owned = New-Object System.Collections.ArrayList

try {
  $baseEnvironment = New-CampusSystemEnvironment -ExecutablePath $script:powerShell
  $script:cmdEnvironment = New-CampusSystemEnvironment -ExecutablePath $script:cmdExe
  $script:baseEnvironment = $baseEnvironment

  $childSleep = New-TestScript "child-sleep.ps1" @('Start-Sleep -Seconds 120')
  $script:childSleep = $childSleep
  $childPidPath = Join-Path $script:testRoot "child.pid"
  $parentScript = New-TestScript "parent-with-child.ps1" @(
    '$child = Start-Process -FilePath (Join-Path $PSHOME "powershell.exe") -ArgumentList ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + $args[1]) -WindowStyle Hidden -PassThru',
    '[IO.File]::WriteAllText($args[0], [string]$child.Id)',
    'Start-Sleep -Seconds 120'
  )
  $normalRunId = [guid]::NewGuid().ToString("N")
  $parent = Start-IsolatedDetachedProcess -FileName $script:powerShell `
    -Arguments ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + (ConvertTo-WindowsCommandLineArgument $parentScript) + " " + (ConvertTo-WindowsCommandLineArgument $childPidPath) + " " + (ConvertTo-WindowsCommandLineArgument $childSleep)) `
    -WorkingDirectory $script:testRoot -Environment $baseEnvironment `
    -OutputPath (Join-Path $script:testRoot "parent.out.log") `
    -ErrorPath (Join-Path $script:testRoot "parent.err.log") `
    -RunId $normalRunId
  $null = $owned.Add($parent)
  Assert-True (Wait-Until { Test-Path $childPidPath } 30000) "CL-CHILD-READY"
  $childPid = [int](Get-Content -Raw -Encoding utf8 $childPidPath).Trim()
  $normalState = New-StateForProcesses $script:testRoot @($parent) $normalRunId
  $normalStatePath = Join-Path $script:testRoot "normal-state.json"
  Save-CampusRunState -StatePath $normalStatePath -State $normalState -ExpectedRepoRoot $script:testRoot
  $normal = Invoke-ScriptFile $cleanupScript @("-Root", $script:testRoot, "-StatePath", $normalStatePath) $repoRoot
  if ($normal.ExitCode -ne 0) {
    throw "CL-NORMAL-EXIT failed code=$($normal.ExitCode) stdout=$($normal.StdOut) stderr=$($normal.StdErr)"
  }
  Assert-True ($null -eq (Get-Process -Id $parent.pid -ErrorAction SilentlyContinue)) "CL-ROOT-STOPPED"
  Assert-True ($null -eq (Get-Process -Id $childPid -ErrorAction SilentlyContinue)) "CL-DESCENDANT-STOPPED"
  Assert-True (-not (Test-Path $normalStatePath)) "CL-STATE-REMOVED"
  $null = $owned.Remove($parent)
  Pass "CL-NORMAL-AND-DESCENDANT"

  $orphanRunId = [guid]::NewGuid().ToString("N")
  $orphanChildPidPath = Join-Path $script:testRoot "orphan-child.pid"
  $orphanParent = Start-IsolatedDetachedProcess -FileName $script:powerShell `
    -Arguments ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + (ConvertTo-WindowsCommandLineArgument $parentScript) + " " + (ConvertTo-WindowsCommandLineArgument $orphanChildPidPath) + " " + (ConvertTo-WindowsCommandLineArgument $childSleep)) `
    -WorkingDirectory $script:testRoot -Environment $baseEnvironment `
    -OutputPath (Join-Path $script:testRoot "orphan-parent.out.log") `
    -ErrorPath (Join-Path $script:testRoot "orphan-parent.err.log") `
    -RunId $orphanRunId
  $null = $owned.Add($orphanParent)
  Assert-True (Wait-Until { Test-Path $orphanChildPidPath } 30000) "CL-ORPHAN-CHILD-READY"
  $orphanChildPid = [int](Get-Content -Raw -Encoding utf8 $orphanChildPidPath).Trim()
  $orphanState = New-StateForProcesses $script:testRoot @($orphanParent) $orphanRunId
  $orphanStatePath = Join-Path $script:testRoot "orphan-state.json"
  Save-CampusRunState -StatePath $orphanStatePath -State $orphanState -ExpectedRepoRoot $script:testRoot
  Stop-VerifiedProcessIdentity -Identity $orphanParent | Out-Null
  $null = $owned.Remove($orphanParent)
  Assert-True (-not [CampusProcessOwnership]::OwnershipMarkerExists([string]$orphanParent.ownershipMarker)) "CL-ORPHAN-MARKER-PRECONDITION"
  $orphanCleanup = Invoke-ScriptFile $cleanupScript @("-Root", $script:testRoot, "-StatePath", $orphanStatePath) $repoRoot
  Assert-True ($orphanCleanup.ExitCode -ne 0) "CL-ORPHAN-EXIT"
  Assert-True ($null -ne (Get-Process -Id $orphanChildPid -ErrorAction SilentlyContinue)) "CL-ORPHAN-DESCENDANT-KEPT"
  Assert-True (Test-Path $orphanStatePath) "CL-ORPHAN-STATE-KEPT"
  $orphanChildProcess = Get-Process -Id $orphanChildPid -ErrorAction Stop
  try {
    $orphanChildIdentity = New-ProcessIdentity -Process $orphanChildProcess
  } finally {
    $orphanChildProcess.Dispose()
  }
  Stop-VerifiedProcessIdentity -Identity $orphanChildIdentity | Out-Null
  Remove-CampusStateFiles -StatePath $orphanStatePath | Out-Null
  Pass "CL-ORPHANED-DESCENDANT-FAIL-CLOSED"

  $inheritedRunId = [guid]::NewGuid().ToString("N")
  $inheritedChildPidPath = Join-Path $script:testRoot "inherited-child.pid"
  $inheritedParentScript = New-TestScript "inherited-parent.ps1" @(
    '$psi = New-Object System.Diagnostics.ProcessStartInfo',
    '$psi.FileName = (Join-Path $PSHOME "powershell.exe")',
    '$psi.Arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + $args[1]',
    '$psi.UseShellExecute = $false',
    '$psi.CreateNoWindow = $true',
    '$child = [System.Diagnostics.Process]::Start($psi)',
    '[IO.File]::WriteAllText($args[0], [string]$child.Id)',
    'Start-Sleep -Seconds 120'
  )
  $inheritedParent = Start-IsolatedDetachedProcess -FileName $script:powerShell `
    -Arguments ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + (ConvertTo-WindowsCommandLineArgument $inheritedParentScript) + " " + (ConvertTo-WindowsCommandLineArgument $inheritedChildPidPath) + " " + (ConvertTo-WindowsCommandLineArgument $childSleep)) `
    -WorkingDirectory $script:testRoot -Environment $baseEnvironment `
    -OutputPath (Join-Path $script:testRoot "inherited-parent.out.log") `
    -ErrorPath (Join-Path $script:testRoot "inherited-parent.err.log") `
    -RunId $inheritedRunId
  $null = $owned.Add($inheritedParent)
  Assert-True (Wait-Until { Test-Path $inheritedChildPidPath } 30000) "CL-INHERITED-CHILD-READY"
  $inheritedChildPid = [int](Get-Content -Raw -Encoding utf8 $inheritedChildPidPath).Trim()
  $inheritedState = New-StateForProcesses $script:testRoot @($inheritedParent) $inheritedRunId
  $inheritedStatePath = Join-Path $script:testRoot "inherited-state.json"
  Save-CampusRunState -StatePath $inheritedStatePath -State $inheritedState -ExpectedRepoRoot $script:testRoot
  try {
    Stop-VerifiedProcessIdentity -Identity $inheritedParent | Out-Null
    $null = $owned.Remove($inheritedParent)
    Assert-True ([CampusProcessOwnership]::OwnershipMarkerExists([string]$inheritedParent.ownershipMarker)) "CL-INHERITED-MARKER-ALIVE"
    Assert-True ([CampusProcessOwnership]::ProcessIdHoldsOwnershipMarker($inheritedChildPid, [string]$inheritedParent.ownershipMarker)) "CL-INHERITED-CHILD-HOLDS-HANDLE"
    $inheritedCleanup = Invoke-ScriptFile $cleanupScript @("-Root", $script:testRoot, "-StatePath", $inheritedStatePath) $repoRoot
    if ($inheritedCleanup.ExitCode -ne 0) {
      throw "CL-INHERITED-EXIT failed code=$($inheritedCleanup.ExitCode) stdout=$($inheritedCleanup.StdOut) stderr=$($inheritedCleanup.StdErr)"
    }
    Assert-True (Wait-Until { $null -eq (Get-Process -Id $inheritedChildPid -ErrorAction SilentlyContinue) } 5000) "CL-INHERITED-CHILD-STOPPED"
    Assert-True (Wait-Until { -not [CampusProcessOwnership]::OwnershipMarkerExists([string]$inheritedParent.ownershipMarker) } 5000) "CL-INHERITED-MARKER-CLEARED"
    Assert-True (-not (Test-Path -LiteralPath $inheritedStatePath)) "CL-INHERITED-STATE-REMOVED"
  } finally {
    $leakedChild = Get-Process -Id $inheritedChildPid -ErrorAction SilentlyContinue
    if ($leakedChild) {
      try { $leakedChild.Kill(); $leakedChild.WaitForExit(5000) | Out-Null } catch { }
      $leakedChild.Dispose()
    }
  }
  Pass "CL-INHERITED-DESCENDANT-AFTER-ROOT-EXIT"

  $repeat = Invoke-ScriptFile $cleanupScript @("-Root", $script:testRoot, "-StatePath", $normalStatePath) $repoRoot
  Assert-True ($repeat.ExitCode -eq 0) "CL-IDEMPOTENT-EXIT"
  Assert-True ($repeat.StdOut.Contains("state_present=false")) "CL-IDEMPOTENT-OUTPUT"
  Pass "CL-IDEMPOTENT"

  $exitedRunId = [guid]::NewGuid().ToString("N")
  $exited = Start-ShortProcess "exited" $exitedRunId
  $exitedState = New-StateForProcesses $script:testRoot @($exited) $exitedRunId
  $exitedStatePath = Join-Path $script:testRoot "exited-state.json"
  Save-CampusRunState -StatePath $exitedStatePath -State $exitedState -ExpectedRepoRoot $script:testRoot
  Assert-True (Wait-Until { $null -eq (Get-Process -Id $exited.pid -ErrorAction SilentlyContinue) } 10000) "CL-EXITED-NATURAL"
  $exitedCleanup = Invoke-ScriptFile $cleanupScript @("-Root", $script:testRoot, "-StatePath", $exitedStatePath) $repoRoot
  Assert-True ($exitedCleanup.ExitCode -eq 0) "CL-EXITED-EXIT"
  Assert-True (-not (Test-Path $exitedStatePath)) "CL-EXITED-STATE-REMOVED"
  Pass "CL-ALREADY-EXITED"

  $recoveryRunId = [guid]::NewGuid().ToString("N")
  $recoveryProcess = Start-SleepingProcess "recovery" $recoveryRunId
  $null = $owned.Add($recoveryProcess)
  $recoveryState = New-StateForProcesses $script:testRoot @($recoveryProcess) $recoveryRunId
  $recoveryPrimaryPath = Join-Path $script:testRoot "recovery-only-state.json"
  Save-CampusRecoveryState -StatePath $recoveryPrimaryPath -State $recoveryState -ExpectedRepoRoot $script:testRoot
  Assert-True (-not (Test-Path -LiteralPath $recoveryPrimaryPath)) "CL-RECOVERY-ONLY-PRIMARY-ABSENT"
  $recoveryCleanup = Invoke-ScriptFile $cleanupScript @("-Root", $script:testRoot, "-StatePath", $recoveryPrimaryPath) $repoRoot
  if ($recoveryCleanup.ExitCode -ne 0) {
    throw "CL-RECOVERY-ONLY-EXIT failed stdout=$($recoveryCleanup.StdOut) stderr=$($recoveryCleanup.StdErr)"
  }
  Assert-True ($null -eq (Get-Process -Id $recoveryProcess.pid -ErrorAction SilentlyContinue)) "CL-RECOVERY-ONLY-STOPPED"
  Assert-True (-not (Test-Path -LiteralPath (Get-CampusRecoveryPath -StatePath $recoveryPrimaryPath))) "CL-RECOVERY-ONLY-REMOVED"
  $null = $owned.Remove($recoveryProcess)
  Pass "CL-RECOVERY-ONLY"

  $mergedRunId = [guid]::NewGuid().ToString("N")
  $mergedP1 = Start-SleepingProcess "merged-1" $mergedRunId
  $mergedP2 = Start-SleepingProcess "merged-2" $mergedRunId
  $null = $owned.Add($mergedP1)
  $null = $owned.Add($mergedP2)
  $mergedPrimaryState = New-StateForProcesses $script:testRoot @($mergedP1) $mergedRunId
  $mergedRecoveryState = New-StateForProcesses $script:testRoot @($mergedP1, $mergedP2) $mergedRunId
  $mergedStatePath = Join-Path $script:testRoot "merged-state.json"
  Save-CampusRunState -StatePath $mergedStatePath -State $mergedPrimaryState -ExpectedRepoRoot $script:testRoot
  Save-CampusRecoveryState -StatePath $mergedStatePath -State $mergedRecoveryState -ExpectedRepoRoot $script:testRoot
  $mergedCleanup = Invoke-ScriptFile $cleanupScript @("-Root", $script:testRoot, "-StatePath", $mergedStatePath) $repoRoot
  if ($mergedCleanup.ExitCode -ne 0) {
    throw "CL-MERGED-EXIT failed code=$($mergedCleanup.ExitCode) stdout=$($mergedCleanup.StdOut) stderr=$($mergedCleanup.StdErr)"
  }
  Assert-True ($null -eq (Get-Process -Id $mergedP1.pid -ErrorAction SilentlyContinue)) "CL-MERGED-P1-STOPPED"
  Assert-True ($null -eq (Get-Process -Id $mergedP2.pid -ErrorAction SilentlyContinue)) "CL-MERGED-P2-STOPPED"
  Assert-True (-not (Test-Path -LiteralPath $mergedStatePath)) "CL-MERGED-PRIMARY-REMOVED"
  Assert-True (-not (Test-Path -LiteralPath (Get-CampusRecoveryPath -StatePath $mergedStatePath))) "CL-MERGED-RECOVERY-REMOVED"
  $null = $owned.Remove($mergedP1)
  $null = $owned.Remove($mergedP2)
  Pass "CL-PRIMARY-AND-RECOVERY-MERGED"

  $conflictRunId1 = [guid]::NewGuid().ToString("N")
  $conflictRunId2 = [guid]::NewGuid().ToString("N")
  $conflictP1 = Start-SleepingProcess "conflict-1" $conflictRunId1
  $conflictP2 = Start-SleepingProcess "conflict-2" $conflictRunId2
  $null = $owned.Add($conflictP1)
  $null = $owned.Add($conflictP2)
  $conflictStatePath = Join-Path $script:testRoot "conflict-state.json"
  Save-CampusRunState -StatePath $conflictStatePath -State (New-StateForProcesses $script:testRoot @($conflictP1) $conflictRunId1) -ExpectedRepoRoot $script:testRoot
  Save-CampusRecoveryState -StatePath $conflictStatePath -State (New-StateForProcesses $script:testRoot @($conflictP2) $conflictRunId2) -ExpectedRepoRoot $script:testRoot
  $conflictCleanup = Invoke-ScriptFile $cleanupScript @("-Root", $script:testRoot, "-StatePath", $conflictStatePath) $repoRoot
  Assert-True ($conflictCleanup.ExitCode -ne 0) "CL-CONFLICT-EXIT"
  Assert-True (Test-ProcessIdentity -Identity $conflictP1) "CL-CONFLICT-P1-KEPT"
  Assert-True (Test-ProcessIdentity -Identity $conflictP2) "CL-CONFLICT-P2-KEPT"
  Assert-True (Test-Path -LiteralPath $conflictStatePath) "CL-CONFLICT-PRIMARY-KEPT"
  Assert-True (Test-Path -LiteralPath (Get-CampusRecoveryPath -StatePath $conflictStatePath)) "CL-CONFLICT-RECOVERY-KEPT"
  Stop-VerifiedProcessIdentity -Identity $conflictP1 | Out-Null
  Stop-VerifiedProcessIdentity -Identity $conflictP2 | Out-Null
  $null = $owned.Remove($conflictP1)
  $null = $owned.Remove($conflictP2)
  Remove-CampusStateFiles -StatePath $conflictStatePath | Out-Null
  Pass "CL-PRIMARY-AND-RECOVERY-CONFLICT-FAIL-CLOSED"

  $mixedRunId = [guid]::NewGuid().ToString("N")
  $mixedOwned = Start-SleepingProcess "mixed-owned" $mixedRunId
  $null = $owned.Add($mixedOwned)
  $unrelatedProc = Start-Process -FilePath $script:powerShell `
    -ArgumentList ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + (ConvertTo-WindowsCommandLineArgument $childSleep)) `
    -WorkingDirectory $script:testRoot -WindowStyle Hidden -PassThru
  try {
    $unrelatedIdentity = New-ProcessIdentity -Process $unrelatedProc
    $forgedIdentity = [pscustomobject]@{
      pid = $unrelatedIdentity.pid
      startTimeUtc = $unrelatedIdentity.startTimeUtc
      processName = $unrelatedIdentity.processName
      executablePath = $unrelatedIdentity.executablePath
      ownershipMarker = $mixedOwned.ownershipMarker
    }
    $mixedState = New-StateForProcesses $script:testRoot @($forgedIdentity) $mixedRunId
    $mixedStatePath = Join-Path $script:testRoot "mixed-event-state.json"
    Save-CampusRunState -StatePath $mixedStatePath -State $mixedState -ExpectedRepoRoot $script:testRoot
    Assert-True ([CampusProcessOwnership]::OwnershipMarkerExists([string]$mixedOwned.ownershipMarker)) "CL-MIXED-EVENT-EXISTS"
    Assert-True (-not [CampusProcessOwnership]::ProcessIdHoldsOwnershipMarker($unrelatedProc.Id, [string]$mixedOwned.ownershipMarker)) "CL-MIXED-UNRELATED-NO-HANDLE"
    $mixedCleanup = Invoke-ScriptFile $cleanupScript @("-Root", $script:testRoot, "-StatePath", $mixedStatePath) $repoRoot
    Assert-True ($mixedCleanup.ExitCode -ne 0) "CL-MIXED-EXIT"
    $unrelatedProc.Refresh()
    Assert-True (-not $unrelatedProc.HasExited) "CL-MIXED-UNRELATED-SURVIVED"
    Assert-True (Test-ProcessIdentity -Identity $mixedOwned) "CL-MIXED-OWNED-SURVIVED"
    Assert-True (Test-Path -LiteralPath $mixedStatePath) "CL-MIXED-STATE-KEPT"
    Remove-CampusStateFiles -StatePath $mixedStatePath | Out-Null
  } finally {
    if ($unrelatedProc -and -not $unrelatedProc.HasExited) {
      try { $unrelatedProc.Kill() } catch { }
      $unrelatedProc.WaitForExit(5000) | Out-Null
    }
    if ($unrelatedProc) { $unrelatedProc.Dispose() }
    Stop-VerifiedProcessIdentity -Identity $mixedOwned | Out-Null
    $null = $owned.Remove($mixedOwned)
  }
  Pass "CL-MIXED-UNRELATED-PROCESS-WITH-LIVE-EVENT-REJECTED"

  $mismatchRunId = [guid]::NewGuid().ToString("N")
  $mismatchProcess = Start-SleepingProcess "mismatch" $mismatchRunId
  $null = $owned.Add($mismatchProcess)
  $mismatchState = New-StateForProcesses $script:testRoot @($mismatchProcess) $mismatchRunId
  $mismatchState.processes[0].startTimeUtc =
    [DateTimeOffset]::Parse($mismatchProcess.startTimeUtc).AddSeconds(-2).ToString("o")
  $mismatchStatePath = Join-Path $script:testRoot "mismatch-state.json"
  Save-CampusRunState -StatePath $mismatchStatePath -State $mismatchState -ExpectedRepoRoot $script:testRoot
  $mismatchCleanup = Invoke-ScriptFile $cleanupScript @("-Root", $script:testRoot, "-StatePath", $mismatchStatePath) $repoRoot
  if ($mismatchCleanup.ExitCode -eq 0) {
    throw "CL-MISMATCH-EXIT failed stdout=$($mismatchCleanup.StdOut) stderr=$($mismatchCleanup.StdErr)"
  }
  Assert-True (Test-ProcessIdentity -Identity $mismatchProcess) "CL-MISMATCH-EXTERNAL-KEPT"
  Assert-True (Test-Path $mismatchStatePath) "CL-MISMATCH-STATE-KEPT"
  Stop-VerifiedProcessIdentity -Identity $mismatchProcess | Out-Null
  $null = $owned.Remove($mismatchProcess)
  Remove-CampusStateFiles -StatePath $mismatchStatePath | Out-Null
  Pass "CL-IDENTITY-MISMATCH-FAIL-CLOSED"

  $pathMismatchRunId = [guid]::NewGuid().ToString("N")
  $pathMismatchProcess = Start-SleepingProcess "path-mismatch" $pathMismatchRunId
  $null = $owned.Add($pathMismatchProcess)
  $pathMismatchState = New-StateForProcesses $script:testRoot @($pathMismatchProcess) $pathMismatchRunId
  $pathMismatchState.processes[0].executablePath = $script:cmdExe
  $pathMismatchStatePath = Join-Path $script:testRoot "path-mismatch-state.json"
  Save-CampusRunState -StatePath $pathMismatchStatePath -State $pathMismatchState -ExpectedRepoRoot $script:testRoot
  $pathMismatchCleanup = Invoke-ScriptFile $cleanupScript @("-Root", $script:testRoot, "-StatePath", $pathMismatchStatePath) $repoRoot
  Assert-True ($pathMismatchCleanup.ExitCode -ne 0) "CL-PATH-MISMATCH-EXIT"
  Assert-True (Test-ProcessIdentity -Identity $pathMismatchProcess) "CL-PATH-MISMATCH-KEPT"
  Assert-True (Test-Path $pathMismatchStatePath) "CL-PATH-MISMATCH-STATE-KEPT"
  Stop-VerifiedProcessIdentity -Identity $pathMismatchProcess | Out-Null
  $null = $owned.Remove($pathMismatchProcess)
  Remove-CampusStateFiles -StatePath $pathMismatchStatePath | Out-Null
  Pass "CL-EXECUTABLE-MISMATCH-FAIL-CLOSED"

  $partialRunId = [guid]::NewGuid().ToString("N")
  $partialValid = Start-SleepingProcess "partial-valid" $partialRunId
  $partialInvalid = Start-SleepingProcess "partial-invalid" $partialRunId
  $null = $owned.Add($partialValid)
  $null = $owned.Add($partialInvalid)
  $partialState = New-StateForProcesses $script:testRoot @($partialValid, $partialInvalid) $partialRunId
  $partialState.processes[1].startTimeUtc =
    [DateTimeOffset]::Parse($partialInvalid.startTimeUtc).AddSeconds(-2).ToString("o")
  $partialStatePath = Join-Path $script:testRoot "partial-state.json"
  Save-CampusRunState -StatePath $partialStatePath -State $partialState -ExpectedRepoRoot $script:testRoot
  $partialCleanup = Invoke-ScriptFile $cleanupScript @("-Root", $script:testRoot, "-StatePath", $partialStatePath) $repoRoot
  Assert-True ($partialCleanup.ExitCode -ne 0) "CL-PARTIAL-EXIT"
  Assert-True (Test-ProcessIdentity -Identity $partialValid) "CL-PARTIAL-VALID-KEPT"
  Assert-True (Test-ProcessIdentity -Identity $partialInvalid) "CL-PARTIAL-INVALID-KEPT"
  Assert-True (Test-Path $partialStatePath) "CL-PARTIAL-STATE-KEPT"
  Stop-VerifiedProcessIdentity -Identity $partialValid | Out-Null
  Stop-VerifiedProcessIdentity -Identity $partialInvalid | Out-Null
  $null = $owned.Remove($partialValid)
  $null = $owned.Remove($partialInvalid)
  Remove-CampusStateFiles -StatePath $partialStatePath | Out-Null
  Pass "CL-PARTIAL-VALIDATION-IS-ATOMIC"

  $otherRoot = Join-Path $script:testRoot "other-worktree"
  New-Item -ItemType Directory -Path $otherRoot | Out-Null
  $foreignState = New-CampusRunState -Root $otherRoot -TargetDatabase ([pscustomobject]@{
    Host = "127.0.0.1"; Port = 5432; DatabaseName = "campus_smoke"
  })
  $foreignStatePath = Join-Path $script:testRoot "foreign-state.json"
  Save-CampusRunState -StatePath $foreignStatePath -State $foreignState -ExpectedRepoRoot $otherRoot
  $foreign = Invoke-ScriptFile $cleanupScript @("-Root", $script:testRoot, "-StatePath", $foreignStatePath) $repoRoot
  Assert-True ($foreign.ExitCode -ne 0) "CL-FOREIGN-ROOT-EXIT"
  Assert-True (Test-Path $foreignStatePath) "CL-FOREIGN-ROOT-STATE-KEPT"
  Remove-CampusStateFiles -StatePath $foreignStatePath | Out-Null
  Pass "CL-FOREIGN-ROOT-REJECTED"

  $runState = New-CampusRunState -Root $script:testRoot -TargetDatabase ([pscustomobject]@{
    Host = "127.0.0.1"; Port = 5432; DatabaseName = "campus_smoke"
  })
  $runStatePath = Join-Path $script:testRoot "run-id-state.json"
  Save-CampusRunState -StatePath $runStatePath -State $runState -ExpectedRepoRoot $script:testRoot
  $wrongRun = Invoke-ScriptFile $cleanupScript @("-Root", $script:testRoot, "-StatePath", $runStatePath, "-ExpectedRunId", "00000000000000000000000000000000") $repoRoot
  Assert-True ($wrongRun.ExitCode -ne 0) "CL-FOREIGN-RUN-EXIT"
  Assert-True (Test-Path $runStatePath) "CL-FOREIGN-RUN-STATE-KEPT"
  $rightRun = Invoke-ScriptFile $cleanupScript @("-Root", $script:testRoot, "-StatePath", $runStatePath, "-ExpectedRunId", [string]$runState.runId) $repoRoot
  Assert-True ($rightRun.ExitCode -eq 0) "CL-MATCH-RUN-EXIT"
  Assert-True (-not (Test-Path $runStatePath)) "CL-MATCH-RUN-REMOVED"
  Pass "CL-RUN-ID-ENFORCED"

  $oldStatePath = Join-Path $script:testRoot "old-state.json"
  [IO.File]::WriteAllText($oldStatePath, '{"services":[]}', [Text.UTF8Encoding]::new($false))
  $old = Invoke-ScriptFile $cleanupScript @("-Root", $script:testRoot, "-StatePath", $oldStatePath) $repoRoot
  Assert-True ($old.ExitCode -ne 0) "CL-OLD-SCHEMA-EXIT"
  Assert-True (Test-Path $oldStatePath) "CL-OLD-SCHEMA-KEPT"
  Remove-Item -LiteralPath $oldStatePath -Force
  Pass "CL-OLD-SCHEMA-REJECTED"

  $corruptStatePath = Join-Path $script:testRoot "corrupt-state.json"
  [IO.File]::WriteAllText($corruptStatePath, '{"schemaVersion":2', [Text.UTF8Encoding]::new($false))
  $corrupt = Invoke-ScriptFile $cleanupScript @("-Root", $script:testRoot, "-StatePath", $corruptStatePath) $repoRoot
  Assert-True ($corrupt.ExitCode -ne 0) "CL-CORRUPT-EXIT"
  Assert-True (Test-Path $corruptStatePath) "CL-CORRUPT-STATE-KEPT"
  Remove-Item -LiteralPath $corruptStatePath -Force
  Pass "CL-CORRUPT-REJECTED"

  $cleanupSource = Get-Content -Raw -Encoding utf8 $cleanupScript
  $stateSource = Get-Content -Raw -Encoding utf8 (Join-Path $scriptRoot "run-state.ps1")
  if ($cleanupSource -match '(?i)taskkill|Stop-Process|Get-Process\s+-Name|LocalPort' -or
      $stateSource -match '(?i)taskkill|Stop-Process|Get-Process\s+-Name|LocalPort') {
    throw "CL-NO-BROAD-KILL failed"
  }
  Pass "CL-NO-BROAD-KILL"

  Write-Output "SUMMARY passed=$($script:passed) failed=0"
} finally {
  foreach ($identity in @($owned)) {
    try { Stop-VerifiedProcessIdentity -Identity $identity | Out-Null } catch { }
  }
  $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
  $resolved = [IO.Path]::GetFullPath($script:testRoot)
  if ($resolved.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase)) {
    Remove-Item -LiteralPath $resolved -Recurse -Force -ErrorAction SilentlyContinue
  }
}
