$ErrorActionPreference = "Stop"
. (Join-Path (Split-Path -Parent $PSScriptRoot) "common.ps1")

$script:passed = 0
function Pass([string]$id) {
  $script:passed++
  Write-Output "PASS $id"
}

function Assert-True([bool]$condition, [string]$id) {
  if (-not $condition) { throw "$id failed" }
}

function Expect-Throws([scriptblock]$action, [string]$id) {
  $thrown = $false
  try { & $action | Out-Null } catch { $thrown = $true }
  if (-not $thrown) { throw "$id expected failure" }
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

$repoRoot = Find-CampusRoot
$scriptRoot = Split-Path -Parent $PSScriptRoot
$script:powerShell = Join-Path $PSHOME "powershell.exe"
$script:testRoot = Join-Path ([IO.Path]::GetTempPath()) ("campus-state-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $script:testRoot | Out-Null
$owned = New-Object System.Collections.ArrayList
$manualProcesses = New-Object System.Collections.ArrayList

try {
  $target = [pscustomobject]@{ Host = "127.0.0.1"; Port = 5432; DatabaseName = "campus_smoke" }
  $state = New-CampusRunState -Root $script:testRoot -TargetDatabase $target
  $statePath = Join-Path $script:testRoot "state.json"
  Save-CampusRunState -StatePath $statePath -State $state -ExpectedRepoRoot $script:testRoot
  $loaded = Read-CampusRunState -StatePath $statePath -ExpectedRepoRoot $script:testRoot
  Assert-True ($loaded.schemaVersion -eq 2) "S-SCHEMA-VERSION"
  Assert-True ([string]$loaded.runId -ceq [string]$state.runId) "S-RUN-ID"
  Assert-True ($loaded.targetDatabase.databaseName -ceq "campus_smoke") "S-DATABASE"
  $secondState = New-CampusRunState -Root $script:testRoot -TargetDatabase $target
  Assert-True ([string]$secondState.runId -cne [string]$state.runId) "S-RUN-ID-UNIQUE"
  Assert-True ((Get-CampusDefaultStatePath -Root $script:testRoot) -ceq
    (Get-CampusDefaultStatePath -Root $script:testRoot)) "S-STATE-PATH-STABLE"
  $stateText = Get-Content -Raw -Encoding utf8 $statePath
  Assert-True (-not $stateText.Contains("CAMPUS_") -and -not $stateText.Contains("password") -and
    -not $stateText.Contains("token")) "S-NO-SECRETS"
  Assert-True (@(Get-ChildItem -LiteralPath $script:testRoot -Filter '*.tmp' -File).Count -eq 0) "S-NO-TEMP"
  Assert-True (@(Get-ChildItem -LiteralPath $script:testRoot -Filter '*.bak' -File).Count -eq 0) "S-NO-BACKUP"
  Pass "S-ATOMIC-SAVE"

  $originalRunId = [string]$loaded.runId
  $replacement = New-CampusRunState -Root $script:testRoot -TargetDatabase $target
  $lockStream = New-Object IO.FileStream($statePath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::None)
  try {
    Expect-Throws { Save-CampusRunState -StatePath $statePath -State $replacement -ExpectedRepoRoot $script:testRoot } "S-REPLACE-FAIL"
  } finally {
    $lockStream.Dispose()
  }
  $preserved = Read-CampusRunState -StatePath $statePath -ExpectedRepoRoot $script:testRoot
  Assert-True ([string]$preserved.runId -ceq $originalRunId) "S-REPLACE-PRESERVED"
  Pass "S-REPLACE-FAILURE-PRESERVES"

  $corruptPath = Join-Path $script:testRoot "corrupt.json"
  [IO.File]::WriteAllText($corruptPath, '{"schemaVersion":2', [Text.UTF8Encoding]::new($false))
  Expect-Throws { Read-CampusRunState -StatePath $corruptPath -ExpectedRepoRoot $script:testRoot } "S-CORRUPT"
  Pass "S-CORRUPT-REJECTED"

  $oldPath = Join-Path $script:testRoot "old.json"
  [IO.File]::WriteAllText($oldPath, '{"schemaVersion":1,"services":[]}', [Text.UTF8Encoding]::new($false))
  Expect-Throws { Read-CampusRunState -StatePath $oldPath -ExpectedRepoRoot $script:testRoot } "S-OLD-SCHEMA"
  $unknownState = New-CampusRunState -Root $script:testRoot -TargetDatabase $target
  $unknownState.schemaVersion = 99
  $unknownPath = Join-Path $script:testRoot "unknown.json"
  [IO.File]::WriteAllText($unknownPath, ($unknownState | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
  Expect-Throws { Read-CampusRunState -StatePath $unknownPath -ExpectedRepoRoot $script:testRoot } "S-UNKNOWN-SCHEMA"
  $incompleteState = New-CampusRunState -Root $script:testRoot -TargetDatabase $target
  $incompleteState.processes = @([ordered]@{
    name = "incomplete"; role = "test"; port = 0; pid = 123; startTimeUtc = [DateTime]::UtcNow.ToString("o")
    executablePath = (Join-Path $PSHOME "powershell.exe"); commandLineMarker = "incomplete"; ownedByRun = $true
  })
  $incompletePath = Join-Path $script:testRoot "incomplete.json"
  [IO.File]::WriteAllText($incompletePath, ($incompleteState | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
  Expect-Throws { Read-CampusRunState -StatePath $incompletePath -ExpectedRepoRoot $script:testRoot } "S-INCOMPLETE-IDENTITY"
  Pass "S-OLD-SCHEMA-REJECTED"

  $arbitraryEventState = New-CampusRunState -Root $script:testRoot -TargetDatabase $target
  $arbitraryEventState.processes = @([ordered]@{
    name = "arb"; role = "test"; port = 0; pid = 123; startTimeUtc = [DateTime]::UtcNow.ToString("o")
    executablePath = (Join-Path $PSHOME "powershell.exe"); ownershipMarker = "event:Local\SomeArbitraryEvent"
    commandLineMarker = "arb"; ownedByRun = $true
  })
  Expect-Throws { Assert-CampusRunState -State $arbitraryEventState -ExpectedRepoRoot $script:testRoot } "S-ARBITRARY-EVENT-REJECTED"

  $otherRunId = [guid]::NewGuid().ToString("N")
  $crossRunEventState = New-CampusRunState -Root $script:testRoot -TargetDatabase $target
  $crossRunEventState.processes = @([ordered]@{
    name = "cross"; role = "test"; port = 0; pid = 123; startTimeUtc = [DateTime]::UtcNow.ToString("o")
    executablePath = (Join-Path $PSHOME "powershell.exe")
    ownershipMarker = ("event:Local\CampusVerifyOwned_" + $otherRunId + "_" + [guid]::NewGuid().ToString("N"))
    commandLineMarker = "cross"; ownedByRun = $true
  })
  Expect-Throws { Assert-CampusRunState -State $crossRunEventState -ExpectedRepoRoot $script:testRoot } "S-CROSS-RUN-EVENT-REJECTED"

  $extraDbFieldState = New-CampusRunState -Root $script:testRoot -TargetDatabase $target
  $extraDbFieldState.targetDatabase["password"] = "SHOULD_NOT_PASS"
  Expect-Throws { Assert-CampusRunState -State $extraDbFieldState -ExpectedRepoRoot $script:testRoot } "S-EXTRA-DB-FIELD-REJECTED"

  $stringBoolState = New-CampusRunState -Root $script:testRoot -TargetDatabase $target
  $stringBoolState.processes = @([ordered]@{
    name = "strbool"; role = "test"; port = 0; pid = 123; startTimeUtc = [DateTime]::UtcNow.ToString("o")
    executablePath = (Join-Path $PSHOME "powershell.exe")
    ownershipMarker = ("event:Local\CampusVerifyOwned_" + [string]$stringBoolState.runId + "_" + [guid]::NewGuid().ToString("N"))
    commandLineMarker = "strbool"; ownedByRun = "true"
  })
  Expect-Throws { Assert-CampusRunState -State $stringBoolState -ExpectedRepoRoot $script:testRoot } "S-STRING-BOOL-REJECTED"
  Pass "S-STRICT-SCHEMA-AND-MARKER-BINDING"

  $foreignPath = Join-Path $script:testRoot "foreign.json"
  $foreignRoot = Join-Path $script:testRoot "foreign-root"
  New-Item -ItemType Directory -Path $foreignRoot | Out-Null
  Assert-True ((Get-CampusDefaultStatePath -Root $script:testRoot) -cne
    (Get-CampusDefaultStatePath -Root $foreignRoot)) "S-STATE-PATH-SCOPED"
  $foreignState = New-CampusRunState -Root $foreignRoot -TargetDatabase $target
  Save-CampusRunState -StatePath $foreignPath -State $foreignState -ExpectedRepoRoot $foreignRoot
  Expect-Throws { Read-CampusRunState -StatePath $foreignPath -ExpectedRepoRoot $script:testRoot } "S-FOREIGN-ROOT"
  Pass "S-FOREIGN-ROOT-REJECTED"

  $launchExisting = Invoke-ScriptFile (Join-Path $scriptRoot "launch.ps1") @(
    "-AllowDatabaseWrites", "-NoVite", "-Root", $script:testRoot, "-StatePath", $statePath
  ) $repoRoot
  Assert-True ($launchExisting.ExitCode -ne 0) "S-EXISTING-STATE-EXIT"
  Assert-True (($launchExisting.StdOut + $launchExisting.StdErr).Contains("existing verification state")) "S-EXISTING-STATE-MESSAGE"
  $recoveryBlockPath = Join-Path $script:testRoot "recovery-block-state.json"
  $recoveryBlockState = New-CampusRunState -Root $script:testRoot -TargetDatabase $target
  Save-CampusRecoveryState -StatePath $recoveryBlockPath -State $recoveryBlockState -ExpectedRepoRoot $script:testRoot
  $launchRecovery = Invoke-ScriptFile (Join-Path $scriptRoot "launch.ps1") @(
    "-AllowDatabaseWrites", "-NoVite", "-Root", $script:testRoot, "-StatePath", $recoveryBlockPath
  ) $repoRoot
  Assert-True ($launchRecovery.ExitCode -ne 0) "S-RECOVERY-STATE-EXIT"
  Assert-True (($launchRecovery.StdOut + $launchRecovery.StdErr).Contains("recovery record")) "S-RECOVERY-STATE-MESSAGE"
  Remove-CampusStateFiles -StatePath $recoveryBlockPath | Out-Null
  Pass "S-EXISTING-STATE-REFUSED"

  $readyPath = Join-Path $script:testRoot "lock-ready"
  $releasePath = Join-Path $script:testRoot "lock-release"
  $holderScript = New-TestScript "lock-holder.ps1" @(
    'param([string]$Root, [string]$Ready, [string]$Release)',
    ('. "' + (Join-Path $scriptRoot "common.ps1") + '"'),
    '$lock = Enter-CampusRunLock -Root $Root -TimeoutMilliseconds 0',
    'try { [IO.File]::WriteAllText($Ready, "ready"); while (-not (Test-Path -LiteralPath $Release)) { Start-Sleep -Milliseconds 100 } } finally { Exit-CampusRunLock -Lock $lock }'
  )
  $baseEnvironment = New-CampusSystemEnvironment -ExecutablePath $script:powerShell
  $holder = Start-IsolatedDetachedProcess -FileName $script:powerShell `
    -Arguments ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + (ConvertTo-WindowsCommandLineArgument $holderScript) + " " + (ConvertTo-WindowsCommandLineArgument $script:testRoot) + " " + (ConvertTo-WindowsCommandLineArgument $readyPath) + " " + (ConvertTo-WindowsCommandLineArgument $releasePath)) `
    -WorkingDirectory $script:testRoot -Environment $baseEnvironment `
    -OutputPath (Join-Path $script:testRoot "holder.out.log") `
    -ErrorPath (Join-Path $script:testRoot "holder.err.log")
  $null = $owned.Add($holder)
  Assert-True (Wait-Until { Test-Path $readyPath } 30000) "S-LOCK-READY"
  Expect-Throws { Enter-CampusRunLock -Root $script:testRoot -TimeoutMilliseconds 0 } "S-LOCK-EXCLUSIVE"

  $cleanupScript = Join-Path $scriptRoot "cleanup.ps1"
  $cleanupDuringLock = Invoke-ScriptFile $cleanupScript @("-Root", $script:testRoot, "-StatePath", $statePath) $repoRoot
  Assert-True ($cleanupDuringLock.ExitCode -ne 0) "S-CLEANUP-LOCK"

  $fakeRoot = Join-Path $script:testRoot "fake-launch-root"
  New-Item -ItemType Directory -Path (Join-Path $fakeRoot "frontend") -Force | Out-Null
  New-Item -ItemType Directory -Path (Join-Path $fakeRoot "backend") -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $fakeRoot "frontend/package.json"), "{}")
  [IO.File]::WriteAllText((Join-Path $fakeRoot "backend/pom.xml"), "<project/>")
  $launchScript = Join-Path $scriptRoot "launch.ps1"
  $launchDuringLock = Invoke-ScriptFile $launchScript @("-AllowDatabaseWrites", "-NoVite", "-Root", $script:testRoot, "-StatePath", (Join-Path $script:testRoot "launch-state.json")) $repoRoot
  Assert-True ($launchDuringLock.ExitCode -ne 0) "S-LAUNCH-LOCK"
  $combined = $launchDuringLock.StdOut + $launchDuringLock.StdErr
  Assert-True ($combined.Contains("already running")) "S-LAUNCH-LOCK-MESSAGE"
  $startBackendScript = Join-Path $scriptRoot "start-backend.ps1"
  $backendDuringLock = Invoke-ScriptFile $startBackendScript @("-Root", $script:testRoot, "-StatePath", (Join-Path $script:testRoot "backend-state.json")) $repoRoot
  Assert-True ($backendDuringLock.ExitCode -ne 0) "S-BACKEND-LOCK"
  $backendCombined = $backendDuringLock.StdOut + $backendDuringLock.StdErr
  Assert-True ($backendCombined.Contains("already running")) "S-BACKEND-LOCK-MESSAGE"
  $lockName = "Local\CampusVerify_" + (Get-CampusRootHash -Root $script:testRoot)
  $spoofedBackend = Invoke-ScriptFile $startBackendScript @(
    "-Root", $script:testRoot, "-StatePath", (Join-Path $script:testRoot "spoofed-backend-state.json"),
    "-LockAlreadyHeld", "-LockName", $lockName, "-RunId", ([guid]::NewGuid().ToString("N"))
  ) $repoRoot
  Assert-True ($spoofedBackend.ExitCode -ne 0) "S-ACTIVE-LOCK-SPOOF-EXIT"
  $spoofedCombined = $spoofedBackend.StdOut + $spoofedBackend.StdErr
  Assert-True (-not $spoofedCombined.Contains("environment file")) "S-ACTIVE-LOCK-SPOOF-BLOCKED"
  Pass "S-ACTIVE-LOCK-SPOOF-REJECTED"
  Pass "S-LOCK-EXCLUDES-LAUNCH-CLEANUP"

  [IO.File]::WriteAllText($releasePath, "release")
  Assert-True (Wait-Until { $null -eq (Get-Process -Id $holder.pid -ErrorAction SilentlyContinue) } 5000) "S-LOCK-HOLDER-EXIT"
  $null = $owned.Remove($holder)

  $nestedReadyPath = Join-Path $script:testRoot "nested-ready"
  $nestedReleasePath = Join-Path $script:testRoot "nested-release"
  $nestedResultPath = Join-Path $script:testRoot "nested-result.txt"
  $nestedOwnerScript = New-TestScript "nested-owner.ps1" @(
    'param([string]$Root, [string]$BackendScript, [string]$NestedStatePath, [string]$Ready, [string]$Release, [string]$ResultPath)',
    ('. "' + (Join-Path $scriptRoot "common.ps1") + '"'),
    '$lock = Enter-CampusRunLock -Root $Root -TimeoutMilliseconds 0',
    'try {',
    '  $msg = ""',
    '  try {',
    '    & $BackendScript -Root $Root -StatePath $NestedStatePath -RunId ([guid]::NewGuid().ToString("N"))',
    '  } catch {',
    '    $msg = $_.Exception.Message',
    '  }',
    '  [IO.File]::WriteAllText($ResultPath, $msg)',
    '  [IO.File]::WriteAllText($Ready, "ready")',
    '  while (-not (Test-Path -LiteralPath $Release)) { Start-Sleep -Milliseconds 100 }',
    '} finally {',
    '  Exit-CampusRunLock -Lock $lock',
    '}'
  )
  $nestedOwner = Start-IsolatedDetachedProcess -FileName $script:powerShell `
    -Arguments ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " +
      (ConvertTo-WindowsCommandLineArgument $nestedOwnerScript) + " " +
      (ConvertTo-WindowsCommandLineArgument $script:testRoot) + " " +
      (ConvertTo-WindowsCommandLineArgument $startBackendScript) + " " +
      (ConvertTo-WindowsCommandLineArgument (Join-Path $script:testRoot "reentrant-backend-state.json")) + " " +
      (ConvertTo-WindowsCommandLineArgument $nestedReadyPath) + " " +
      (ConvertTo-WindowsCommandLineArgument $nestedReleasePath) + " " +
      (ConvertTo-WindowsCommandLineArgument $nestedResultPath)) `
    -WorkingDirectory $script:testRoot -Environment $baseEnvironment `
    -OutputPath (Join-Path $script:testRoot "nested-owner.out.log") `
    -ErrorPath (Join-Path $script:testRoot "nested-owner.err.log")
  $null = $owned.Add($nestedOwner)
  Assert-True (Wait-Until { Test-Path -LiteralPath $nestedReadyPath } 30000) "S-INPROCESS-NESTED-READY"
  $nestedMessage = Get-Content -Raw -Encoding utf8 $nestedResultPath
  Assert-True (-not $nestedMessage.Contains("already running")) "S-INPROCESS-NESTED-NO-DEADLOCK"
  if (-not $nestedMessage.Contains("environment file")) {
    throw "S-INPROCESS-NESTED-REACHED-CONFIG failed message=$nestedMessage"
  }
  Expect-Throws { Enter-CampusRunLock -Root $script:testRoot -TimeoutMilliseconds 0 } "S-INPROCESS-OUTER-LOCK-STILL-HELD"
  [IO.File]::WriteAllText($nestedReleasePath, "release")
  Assert-True (Wait-Until { $null -eq (Get-Process -Id $nestedOwner.pid -ErrorAction SilentlyContinue) } 5000) "S-INPROCESS-NESTED-EXIT"
  $null = $owned.Remove($nestedOwner)
  Pass "S-INPROCESS-NESTED-REENTRANT"

  $lock = Enter-CampusRunLock -Root $script:testRoot -TimeoutMilliseconds 0
  Exit-CampusRunLock -Lock $lock
  Pass "S-LOCK-RELEASE"

  $abandonReady = Join-Path $script:testRoot "abandon-ready"
  $abandonScript = New-TestScript "abandon-lock.ps1" @(
    'param([string]$Root, [string]$Ready)',
    ('. "' + (Join-Path $scriptRoot "common.ps1") + '"'),
    '$lock = Enter-CampusRunLock -Root $Root -TimeoutMilliseconds 0',
    '[IO.File]::WriteAllText($Ready, "ready")',
    'exit 0'
  )
  $abandonParts = @("-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File",
    (ConvertTo-WindowsCommandLineArgument $abandonScript),
    (ConvertTo-WindowsCommandLineArgument $script:testRoot),
    (ConvertTo-WindowsCommandLineArgument $abandonReady))
  $abandon = Start-Process -FilePath $script:powerShell -ArgumentList ($abandonParts -join " ") `
    -WorkingDirectory $script:testRoot -WindowStyle Hidden -PassThru
  $null = $manualProcesses.Add($abandon)
  Assert-True (Wait-Until { Test-Path $abandonReady } 30000) "S-ABANDON-READY"
  Assert-True ($abandon.WaitForExit(30000)) "S-ABANDON-EXIT"
  $abandonedLock = Enter-CampusRunLock -Root $script:testRoot -TimeoutMilliseconds 2000
  Assert-True ($null -ne $abandonedLock.Mutex) "S-ABANDON-RECOVERED"
  Exit-CampusRunLock -Lock $abandonedLock
  $null = $manualProcesses.Remove($abandon)
  Pass "S-ABANDONED-LOCK-RECOVERY"

  Write-Output "SUMMARY passed=$($script:passed) failed=0"
} finally {
  foreach ($identity in @($owned)) {
    try { Stop-VerifiedProcessIdentity -Identity $identity | Out-Null } catch { }
  }
  foreach ($process in @($manualProcesses)) {
    if ($process -and -not $process.HasExited) {
      try { $process.Kill() } catch { }
    }
    if ($process) { $process.Dispose() }
  }
  $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
  $resolved = [IO.Path]::GetFullPath($script:testRoot)
  if ($resolved.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase)) {
    Remove-Item -LiteralPath $resolved -Recurse -Force -ErrorAction SilentlyContinue
  }
}
