$ErrorActionPreference = "Stop"
. (Join-Path (Split-Path -Parent $PSScriptRoot) "common.ps1")

$script:passed = 0
$script:gaps = 0

function Pass([string]$id) {
  $script:passed++
  Write-Output "PASS $id"
}

function Gap([string]$id, [string]$reason) {
  $script:gaps++
  Write-Output "GAP $id $reason"
}

function Assert-True([bool]$condition, [string]$id) {
  if (-not $condition) {
    throw "$id failed"
  }
}

function Expect-Throws([scriptblock]$action, [string]$messagePart, [string]$id) {
  $thrown = $false
  try {
    & $action | Out-Null
  } catch {
    $thrown = $true
    if ($_.Exception.Message.IndexOf($messagePart, [StringComparison]::OrdinalIgnoreCase) -lt 0) {
      throw "$id returned an unexpected error"
    }
  }
  if (-not $thrown) {
    throw "$id expected failure"
  }
}

function Wait-Until([scriptblock]$condition, [int]$milliseconds = 5000) {
  $deadline = [DateTime]::UtcNow.AddMilliseconds($milliseconds)
  while ([DateTime]::UtcNow -lt $deadline) {
    if (& $condition) {
      return $true
    }
    Start-Sleep -Milliseconds 100
  }
  return $false
}

function New-TestScript([string]$name, [string[]]$lines) {
  $path = Join-Path $script:testRoot $name
  [IO.File]::WriteAllLines($path, $lines, [Text.UTF8Encoding]::new($true))
  return $path
}

function Invoke-ScriptProcess(
  [string]$scriptPath,
  [string[]]$arguments,
  [hashtable]$environment,
  [bool]$waitForExit = $true,
  [int]$timeoutSeconds = 20
) {
  $argumentParts = @(
    "-NoProfile",
    "-NonInteractive",
    "-ExecutionPolicy",
    "Bypass",
    "-File",
    (ConvertTo-WindowsCommandLineArgument $scriptPath)
  )
  foreach ($argument in $arguments) {
    $argumentParts += ConvertTo-WindowsCommandLineArgument $argument
  }
  return Invoke-IsolatedProcess -FileName $script:powerShell `
    -Arguments ($argumentParts -join " ") -WorkingDirectory $script:testRoot `
    -Environment $environment -TimeoutSeconds $timeoutSeconds
}

function Invoke-ScriptFile(
  [string]$scriptPath,
  [string[]]$arguments,
  [string]$workingDirectory
) {
  $stdout = Join-Path $script:testRoot ("stdout-" + [guid]::NewGuid().ToString("N") + ".log")
  $stderr = Join-Path $script:testRoot ("stderr-" + [guid]::NewGuid().ToString("N") + ".log")
  $argumentParts = @(
    "-NoProfile",
    "-NonInteractive",
    "-ExecutionPolicy",
    "Bypass",
    "-File",
    (ConvertTo-WindowsCommandLineArgument $scriptPath)
  )
  foreach ($argument in $arguments) {
    $argumentParts += ConvertTo-WindowsCommandLineArgument $argument
  }
  $process = Start-Process -FilePath $script:powerShell -ArgumentList ($argumentParts -join " ") `
    -WorkingDirectory $workingDirectory -WindowStyle Hidden -RedirectStandardOutput $stdout `
    -RedirectStandardError $stderr -PassThru
  if (-not $process.WaitForExit(30000)) {
    try { $process.Kill() } catch { }
    throw "Script invocation timed out."
  }
  $process.WaitForExit()
  $exitCode = $process.ExitCode
  $process.Dispose()
  return [pscustomobject]@{
    ExitCode = $exitCode
    StdOut = if (Test-Path $stdout) { Get-Content -Raw -Encoding utf8 $stdout } else { "" }
    StdErr = if (Test-Path $stderr) { Get-Content -Raw -Encoding utf8 $stderr } else { "" }
  }
}

$repoRoot = Find-CampusRoot
$scriptRoot = Split-Path -Parent $PSScriptRoot
$script:powerShell = Join-Path $PSHOME "powershell.exe"
$cjk = ([string][char]0x6D4B) + ([string][char]0x8BD5)
$script:testRoot = Join-Path ([IO.Path]::GetTempPath()) ("campus-runtime-" + $cjk + " path-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $script:testRoot | Out-Null
$owned = New-Object System.Collections.ArrayList
$listener = $null

try {
  $baseEnvironment = New-CampusSystemEnvironment -ExecutablePath $script:powerShell

  $echoScript = New-TestScript "echo.ps1" @(
    'Write-Output ("OUT:" + $args[0])',
    '[Console]::Error.WriteLine("ERR:" + $args[0])'
  )
  $echo = Invoke-ScriptProcess -scriptPath $echoScript -arguments @("PROCESS-START") `
    -environment $baseEnvironment
  Assert-True ($echo.ExitCode -eq 0) "R-PSI-EXIT"
  Assert-True (([string]$echo.StdOut).Contains("OUT:PROCESS-START")) "R-PSI-STDOUT"
  Assert-True (([string]$echo.StdErr).Contains("ERR:PROCESS-START")) "R-PSI-STDERR"
  Pass "R-PSI-REAL-PROCESS"

  $timeoutPidPath = Join-Path $script:testRoot "timeout.pid"
  $timeoutScript = New-TestScript "timeout.ps1" @(
    '[IO.File]::WriteAllText($args[0], [string]$PID)',
    'Start-Sleep -Seconds 10'
  )
  Expect-Throws {
    Invoke-ScriptProcess -scriptPath $timeoutScript -arguments @($timeoutPidPath) `
      -environment $baseEnvironment -timeoutSeconds 4
  } "timed out" "R-TIMEOUT"
  $timeoutPid = 0
  if (Test-Path $timeoutPidPath) {
    [void][int]::TryParse((Get-Content -Raw -Encoding utf8 $timeoutPidPath).Trim(), [ref]$timeoutPid)
  }
  Assert-True ($timeoutPid -gt 0) "R-TIMEOUT-PID"
  Assert-True (Wait-Until { $null -eq (Get-Process -Id $timeoutPid -ErrorAction SilentlyContinue) } 5000) "R-TIMEOUT-EXIT"
  Pass "R-TIMEOUT-EXIT"

  $launcherPidPath = Join-Path $script:testRoot "launcher.pid"
  $launcherScript = New-TestScript "launcher-child.ps1" @(
    '[IO.File]::WriteAllText($args[0], [string]$PID)',
    'Write-Output "STDOUT_MARKER"',
    '[Console]::Error.WriteLine("STDERR_MARKER")',
    'Start-Sleep -Seconds 20'
  )
  $launcherOut = Join-Path $script:testRoot "launcher.out.log"
  $launcherErr = Join-Path $script:testRoot "launcher.err.log"
  $launcher = Start-IsolatedDetachedProcess -FileName $script:powerShell `
    -Arguments ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + (ConvertTo-WindowsCommandLineArgument $launcherScript) + " " + (ConvertTo-WindowsCommandLineArgument $launcherPidPath)) `
    -WorkingDirectory $script:testRoot -Environment $baseEnvironment `
    -OutputPath $launcherOut -ErrorPath $launcherErr
  $null = $owned.Add($launcher)
  Assert-True ($launcher.pid -gt 0) "R-LAUNCHER-PID"
  Assert-True (-not [string]::IsNullOrWhiteSpace($launcher.startTimeUtc)) "R-LAUNCHER-TIME"
  Assert-True (-not [string]::IsNullOrWhiteSpace($launcher.processName)) "R-LAUNCHER-NAME"
  Assert-True (Test-ProcessIdentity -Identity $launcher) "R-LAUNCHER-IDENTITY"
  Assert-True (Wait-Until {
    (Test-Path $launcherOut) -and (Test-Path $launcherErr) -and
      ((Get-Content -Raw -Encoding utf8 $launcherOut) -match "STDOUT_MARKER") -and
      ((Get-Content -Raw -Encoding utf8 $launcherErr) -match "STDERR_MARKER")
  } 5000) "R-LAUNCHER-LOGS"
  $staleIdentities = @(Get-ChildItem -LiteralPath $script:testRoot -Filter "child-*.identity.json" -ErrorAction SilentlyContinue)
  Assert-True ($staleIdentities.Count -eq 0) "R-LAUNCHER-AUTO-IDENTITY-CLEANUP"
  Pass "R-LAUNCHER-IDENTITY"
  Pass "R-LAUNCHER-CJK-SPACE-PATH"
  Pass "R-LAUNCHER-LOG-SEPARATION"
  Pass "R-LAUNCHER-AUTO-IDENTITY-CLEANUP"

  Stop-VerifiedProcessIdentity -Identity $launcher | Out-Null
  $null = $owned.Remove($launcher)
  Assert-True (Wait-Until { $null -eq (Get-Process -Id $launcher.pid -ErrorAction SilentlyContinue) } 5000) "R-LAUNCHER-STOP"
  Pass "R-LAUNCHER-STOP"

  $identityGuardScript = New-TestScript "identity-guard.ps1" @('Start-Sleep -Seconds 20')
  $identityGuard = Start-IsolatedDetachedProcess -FileName $script:powerShell `
    -Arguments ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + (ConvertTo-WindowsCommandLineArgument $identityGuardScript)) `
    -WorkingDirectory $script:testRoot -Environment $baseEnvironment `
    -OutputPath (Join-Path $script:testRoot "identity-guard.out.log") `
    -ErrorPath (Join-Path $script:testRoot "identity-guard.err.log")
  $null = $owned.Add($identityGuard)
  $wrongIdentity = $identityGuard | Select-Object *
  $wrongIdentity.startTimeUtc = [DateTimeOffset]::Parse($identityGuard.startTimeUtc).AddSeconds(-1).ToString("o")
  Expect-Throws {
    Stop-VerifiedProcessIdentity -Identity $wrongIdentity | Out-Null
  } "identity no longer matches" "R-PID-REUSE-GUARD"
  Assert-True (Test-ProcessIdentity -Identity $identityGuard) "R-PID-REUSE-EXTERNAL-PRESERVED"
  Stop-VerifiedProcessIdentity -Identity $identityGuard | Out-Null
  $null = $owned.Remove($identityGuard)
  Pass "R-PID-REUSE-GUARD"

  $whereExe = Join-Path ([Environment]::GetEnvironmentVariable("SystemRoot", "Process")) "System32\where.exe"
  $immediateIdentityPath = Join-Path $script:testRoot "immediate.identity.json"
  Expect-Throws {
    Start-IsolatedDetachedProcess -FileName $whereExe `
      -Arguments "/Q where.exe" `
      -WorkingDirectory $script:testRoot -Environment $baseEnvironment `
      -OutputPath (Join-Path $script:testRoot "immediate.out.log") `
      -ErrorPath (Join-Path $script:testRoot "immediate.err.log") `
      -IdentityPath $immediateIdentityPath
  } "exited" "R-LAUNCHER-IMMEDIATE-EXIT"
  if (Test-Path -LiteralPath $immediateIdentityPath -PathType Leaf) {
    $exitedIdentity = Read-ProcessIdentityFile -Path $immediateIdentityPath
    Assert-True (-not (Test-ProcessIdentity -Identity $exitedIdentity)) "R-LAUNCHER-IMMEDIATE-EXIT-NOT-ALIVE"
  }
  Pass "R-LAUNCHER-IMMEDIATE-EXIT"

  $malformedIdentityPath = Join-Path $script:testRoot "malformed.identity.json"
  $malformedLauncher = New-TestScript "malformed-launcher.ps1" @(
    '$fileName = $env:CAMPUS_CHILD_EXE',
    '$arguments = $env:CAMPUS_CHILD_ARGUMENTS',
    '$workingDirectory = $env:CAMPUS_CHILD_WORKDIR',
    '$outputPath = $env:CAMPUS_CHILD_OUT',
    '$errorPath = $env:CAMPUS_CHILD_ERR',
    '$identityPath = $env:CAMPUS_CHILD_IDENTITY',
    '$process = Start-Process -FilePath $fileName -ArgumentList $arguments -WorkingDirectory $workingDirectory -WindowStyle Hidden -RedirectStandardOutput $outputPath -RedirectStandardError $errorPath -PassThru',
    '$identity = [pscustomobject]@{ pid = $process.Id; startTimeUtc = $process.StartTime.ToUniversalTime().ToString("o"); processName = $process.ProcessName; unexpected = "MALFORMED" }',
    '[IO.File]::WriteAllText($identityPath, ($identity | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))',
    'Write-Output "MALFORMED_LAUNCHER_RESPONSE"'
  )
  $malformedSleep = New-TestScript "malformed-sleep.ps1" @('Start-Sleep -Seconds 20')
  Expect-Throws {
    Start-IsolatedDetachedProcess -FileName $script:powerShell `
      -Arguments ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + (ConvertTo-WindowsCommandLineArgument $malformedSleep)) `
      -WorkingDirectory $script:testRoot -Environment $baseEnvironment `
      -OutputPath (Join-Path $script:testRoot "malformed.out.log") `
      -ErrorPath (Join-Path $script:testRoot "malformed.err.log") `
      -IdentityPath $malformedIdentityPath -LauncherPath $malformedLauncher
  } "structured identity" "R-LAUNCHER-MALFORMED"
  $malformedIdentity = Read-ProcessIdentityFile -Path $malformedIdentityPath -AllowAdditionalProperties
  Assert-True (Wait-Until { $null -eq (Get-Process -Id $malformedIdentity.pid -ErrorAction SilentlyContinue) } 5000) "R-LAUNCHER-MALFORMED-RECOVERY"
  Pass "R-LAUNCHER-MALFORMED-RECOVERY"

  $orphanIdentityPath = Join-Path $script:testRoot "orphan.identity.json"
  $orphanScript = New-TestScript "orphan.ps1" @(
    'Start-Sleep -Seconds 30'
  )
  Expect-Throws {
    Start-IsolatedDetachedProcess -FileName $script:powerShell `
      -Arguments ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + (ConvertTo-WindowsCommandLineArgument $orphanScript)) `
      -WorkingDirectory $script:testRoot -Environment $baseEnvironment `
      -OutputPath (Join-Path $script:testRoot "orphan.out.log") `
      -ErrorPath (Join-Path $script:testRoot "orphan.err.log") `
      -IdentityPath $orphanIdentityPath `
      -LauncherTimeoutSeconds 4 -LauncherPostStartDelayMilliseconds 10000
  } "timed out" "R-LAUNCHER-TIMEOUT"
  Assert-True (Test-Path -LiteralPath $orphanIdentityPath) "R-LAUNCHER-ORPHAN-IDENTITY"
  $orphanIdentity = Read-ProcessIdentityFile -Path $orphanIdentityPath
  Assert-True (Wait-Until { $null -eq (Get-Process -Id $orphanIdentity.pid -ErrorAction SilentlyContinue) } 5000) "R-LAUNCHER-ORPHAN-RECOVERY"
  Pass "R-LAUNCHER-ORPHAN-RECOVERY"

  $sleepScript = New-TestScript "rollback-sleep.ps1" @('Start-Sleep -Seconds 30')
  $rollbackIdentities = @()
  foreach ($index in 1..3) {
    $identity = Start-IsolatedDetachedProcess -FileName $script:powerShell `
      -Arguments ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + (ConvertTo-WindowsCommandLineArgument $sleepScript)) `
      -WorkingDirectory $script:testRoot -Environment $baseEnvironment `
      -OutputPath (Join-Path $script:testRoot "rollback-$index.out.log") `
      -ErrorPath (Join-Path $script:testRoot "rollback-$index.err.log")
    $null = $owned.Add($identity)
    $rollbackIdentities += $identity
  }
  $rollbackStatePath = Join-Path $script:testRoot "rollback-success.state.json"
  Save-State $rollbackStatePath ([ordered]@{ services = @(); gateway = $null })
  Assert-True (Test-Path -LiteralPath $rollbackStatePath -PathType Leaf) "R-ROLLBACK-STATE-CREATED"
  $rollbackOutcome = Invoke-OwnedStartupRollback -StatePath $rollbackStatePath -Identities $rollbackIdentities
  Assert-True $rollbackOutcome.Succeeded "R-ROLLBACK-OUTCOME"
  Assert-True $rollbackOutcome.StateRemoved "R-ROLLBACK-STATE-REMOVED"
  Assert-True (-not (Test-Path -LiteralPath $rollbackStatePath)) "R-ROLLBACK-STATE-DELETED"
  $rollbackResults = @($rollbackOutcome.Stopped)
  Assert-True ($rollbackResults.Count -eq 3) "R-ROLLBACK-COUNT"
  Assert-True ($rollbackResults[0].Identity.pid -eq $rollbackIdentities[2].pid) "R-ROLLBACK-ORDER-1"
  Assert-True ($rollbackResults[1].Identity.pid -eq $rollbackIdentities[1].pid) "R-ROLLBACK-ORDER-2"
  Assert-True ($rollbackResults[2].Identity.pid -eq $rollbackIdentities[0].pid) "R-ROLLBACK-ORDER-3"
  foreach ($identity in $rollbackIdentities) {
    Assert-True ($null -eq (Get-Process -Id $identity.pid -ErrorAction SilentlyContinue)) "R-ROLLBACK-EXIT"
    $null = $owned.Remove($identity)
  }
  Pass "R-STARTUP-FAILURE-REVERSE-ROLLBACK"
  Pass "R-ROLLBACK-SUCCESS-DELETES-STATE"

  $preservedStatePath = Join-Path $script:testRoot "rollback-failure.state.json"
  $failProc1 = Start-IsolatedDetachedProcess -FileName $script:powerShell `
    -Arguments ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + (ConvertTo-WindowsCommandLineArgument $sleepScript)) `
    -WorkingDirectory $script:testRoot -Environment $baseEnvironment `
    -OutputPath (Join-Path $script:testRoot "rb-fail-1.out.log") `
    -ErrorPath (Join-Path $script:testRoot "rb-fail-1.err.log")
  $null = $owned.Add($failProc1)
  $failProc2 = Start-IsolatedDetachedProcess -FileName $script:powerShell `
    -Arguments ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + (ConvertTo-WindowsCommandLineArgument $sleepScript)) `
    -WorkingDirectory $script:testRoot -Environment $baseEnvironment `
    -OutputPath (Join-Path $script:testRoot "rb-fail-2.out.log") `
    -ErrorPath (Join-Path $script:testRoot "rb-fail-2.err.log")
  $null = $owned.Add($failProc2)
  $tamperedProc1 = $failProc1 | Select-Object *
  $tamperedProc1.startTimeUtc = [DateTimeOffset]::Parse($failProc1.startTimeUtc).AddSeconds(-2).ToString("o")
  Save-State $preservedStatePath ([ordered]@{
    services = @([ordered]@{ name = "seat"; pid = $failProc1.pid; startTime = $failProc1.startTimeUtc; port = 8092 })
  })
  $failedOutcome = Invoke-OwnedStartupRollback -StatePath $preservedStatePath -Identities @($tamperedProc1, $failProc2)
  Assert-True (-not $failedOutcome.Succeeded) "R-ROLLBACK-FAIL-FLAG"
  Assert-True (-not $failedOutcome.StateRemoved) "R-ROLLBACK-FAIL-STATE-FLAG"
  Assert-True (Test-Path -LiteralPath $preservedStatePath -PathType Leaf) "R-ROLLBACK-FAIL-STATE-PRESERVED"
  Assert-True ($failedOutcome.RemainingIdentities.Count -eq 1) "R-ROLLBACK-FAIL-REMAINING"
  Assert-True ($null -eq (Get-Process -Id $failProc2.pid -ErrorAction SilentlyContinue)) "R-ROLLBACK-FAIL-VALID-STOPPED"
  $null = $owned.Remove($failProc2)
  Assert-True (Test-ProcessIdentity -Identity $failProc1) "R-ROLLBACK-FAIL-MISMATCH-PRESERVED"
  Stop-VerifiedProcessIdentity -Identity $failProc1 | Out-Null
  $null = $owned.Remove($failProc1)
  Pass "R-ROLLBACK-FAILURE-PRESERVES-STATE"

  $launch = Join-Path $scriptRoot "launch.ps1"
  $reuseResult = Invoke-ScriptFile -scriptPath $launch -arguments @("-ReuseCurrent") -workingDirectory $repoRoot
  Assert-True ($reuseResult.ExitCode -ne 0) "R-LAUNCH-REUSE-EXIT"
  Assert-True (([string]$reuseResult.StdErr + [string]$reuseResult.StdOut).Contains("ReuseCurrent is disabled")) "R-LAUNCH-REUSE-MESSAGE"
  Pass "R-LAUNCH-REUSE-REAL-REJECT"

  $unauthorized = Invoke-ScriptFile -scriptPath $launch -arguments @() -workingDirectory $repoRoot
  Assert-True ($unauthorized.ExitCode -ne 0) "R-LAUNCH-WRITE-EXIT"
  Assert-True (([string]$unauthorized.StdErr + [string]$unauthorized.StdOut).Contains("Database writes are disabled")) "R-LAUNCH-WRITE-MESSAGE"
  Pass "R-LAUNCH-WRITE-REAL-REJECT"

  $fakeRoot = Join-Path $script:testRoot "fake-repo"
  New-Item -ItemType Directory -Path $fakeRoot | Out-Null
  [IO.File]::WriteAllLines((Join-Path $fakeRoot ".env.local"), @(
    "CAMPUS_SMOKE_DB_URL=jdbc:postgresql://127.0.0.1:5432/campus_smoke",
    "CAMPUS_SMOKE_DB_USER=campus_smoke",
    "CAMPUS_SMOKE_DB_PASSWORD=SMOKE_TEST_MARKER",
    "CAMPUS_DEMO_PASSWORD=DEMO_TEST_MARKER"
  ), [Text.UTF8Encoding]::new($false))
  $startBackend = Join-Path $scriptRoot "start-backend.ps1"
  $fakeState = Join-Path $script:testRoot "unauthorized-state.json"
  $startResult = Invoke-ScriptFile -scriptPath $startBackend `
    -arguments @("-Root", $fakeRoot, "-StatePath", $fakeState) -workingDirectory $repoRoot
  Assert-True ($startResult.ExitCode -ne 0) "R-START-BACKEND-WRITE-EXIT"
  $startOutput = [string]$startResult.StdErr + [string]$startResult.StdOut
  Assert-True ($startOutput.Contains("Database writes are disabled")) "R-START-BACKEND-WRITE-MESSAGE"
  Assert-True (-not (Test-Path $fakeState)) "R-START-BACKEND-NO-STATE"
  Pass "R-START-BACKEND-WRITE-REAL-REJECT"

  try {
    $listener = New-Object System.Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 5176)
    $listener.Start()
  } catch {
    if ($listener) {
      try { $listener.Stop() } catch { }
      $listener = $null
    }
    Gap "R-PORT-5176" "port could not be reserved safely"
  }
  if ($listener) {
    try {
      $portResult = Invoke-ScriptFile -scriptPath $launch -arguments @("-AllowDatabaseWrites") -workingDirectory $repoRoot
    } finally {
      $listener.Stop()
      $listener = $null
    }
    Assert-True ($portResult.ExitCode -ne 0) "R-PORT-5176-EXIT"
    Assert-True (([string]$portResult.StdErr + [string]$portResult.StdOut).Contains("5176")) "R-PORT-5176-MESSAGE"
    Pass "R-PORT-5176-REAL-REJECT"
  }

  $missingViteRoot = Join-Path $script:testRoot "missing-vite-repo"
  New-Item -ItemType Directory -Path (Join-Path $missingViteRoot "frontend") -Force | Out-Null
  New-Item -ItemType Directory -Path (Join-Path $missingViteRoot "backend") -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $missingViteRoot "frontend/package.json"), "{}")
  [IO.File]::WriteAllText((Join-Path $missingViteRoot "backend/pom.xml"), "<project/>")
  $backendCalledMarker = Join-Path $script:testRoot "backend-called.marker"
  $markerBackendScript = New-TestScript "marker-backend.ps1" @(
    'param([string]$Root, [string]$StatePath, [switch]$StartMailpit, [switch]$AllowDatabaseWrites)',
    ("[IO.File]::WriteAllText(" + (ConvertTo-WindowsCommandLineArgument $backendCalledMarker).Replace('"', "'") + ', "CALLED")')
  )
  $missingViteState = Join-Path $script:testRoot "missing-vite.state.json"
  $missingViteResult = Invoke-ScriptFile -scriptPath $launch `
    -arguments @("-AllowDatabaseWrites", "-Root", $missingViteRoot, "-StatePath", $missingViteState, "-BackendScriptPath", $markerBackendScript) `
    -workingDirectory $repoRoot
  Assert-True ($missingViteResult.ExitCode -ne 0) "R-LAUNCH-MISSING-VITE-EXIT"
  Assert-True (([string]$missingViteResult.StdErr + [string]$missingViteResult.StdOut).Contains("vite")) "R-LAUNCH-MISSING-VITE-MSG"
  Assert-True (-not (Test-Path -LiteralPath $backendCalledMarker)) "R-LAUNCH-MISSING-VITE-NO-BACKEND"
  Assert-True (-not (Test-Path -LiteralPath $missingViteState)) "R-LAUNCH-MISSING-VITE-NO-STATE"
  Pass "R-LAUNCH-MISSING-VITE-PREFLIGHT"

  $node = (Get-Command node.exe -CommandType Application -ErrorAction Stop).Source
  $viteFailRoot = Join-Path $script:testRoot "vite-fail-repo"
  New-Item -ItemType Directory -Path (Join-Path $viteFailRoot "frontend/node_modules/vite/bin") -Force | Out-Null
  New-Item -ItemType Directory -Path (Join-Path $viteFailRoot "backend") -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $viteFailRoot "frontend/package.json"), "{}")
  [IO.File]::WriteAllText((Join-Path $viteFailRoot "backend/pom.xml"), "<project/>")
  [IO.File]::WriteAllText(
    (Join-Path $viteFailRoot "frontend/node_modules/vite/bin/vite.js"),
    "setTimeout(() => {}, 30000);"
  )
  $fakeGatewayJs = Join-Path $script:testRoot "fake-gateway.js"
  [IO.File]::WriteAllText($fakeGatewayJs, "setTimeout(() => {}, 30000);")
  $fakeGatewayIdFile = Join-Path $script:testRoot "fake-gateway.identity.json"
  $fakeBackendScript = New-TestScript "fake-backend-ok.ps1" @(
    'param([string]$Root, [string]$StatePath, [switch]$StartMailpit, [switch]$AllowDatabaseWrites)',
    ('. "' + (Join-Path $scriptRoot "common.ps1") + '"'),
    ('$nodeExe = "' + $node + '"'),
    ('$gwEnv = New-IsolatedProcessEnvironment -Role Gateway -ExecutablePath $nodeExe'),
    ('$gw = Start-IsolatedDetachedProcess -FileName $nodeExe -Arguments (ConvertTo-WindowsCommandLineArgument "' + $fakeGatewayJs + '") -WorkingDirectory $Root -Environment $gwEnv -OutputPath "' + (Join-Path $script:testRoot "fgw.out.log") + '" -ErrorPath "' + (Join-Path $script:testRoot "fgw.err.log") + '" -IdentityPath "' + $fakeGatewayIdFile + '"'),
    ('Save-State $StatePath ([ordered]@{ isolated = $true; reuseBackend = $false; root = $Root; runDir = (Split-Path -Parent $StatePath); tokenFile = $null; services = @(); gateway = [ordered]@{ pid = $gw.pid; startTime = $gw.startTimeUtc; port = 18171 }; mailpit = $null; createdFrontendEnv = $false })')
  )
  $ephemeralPortProbe = New-Object System.Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0)
  $ephemeralPortProbe.Start()
  $freeBackendPort = ([System.Net.IPEndPoint]$ephemeralPortProbe.LocalEndpoint).Port
  $ephemeralPortProbe.Stop()

  $viteFailState = Join-Path $script:testRoot "vite-fail.state.json"
  $viteFailResult = Invoke-ScriptFile -scriptPath $launch `
    -arguments @("-AllowDatabaseWrites", "-Root", $viteFailRoot, "-StatePath", $viteFailState, "-BackendScriptPath", $fakeBackendScript, "-BackendPorts", [string]$freeBackendPort, "-ViteReadyTimeoutSeconds", "2") `
    -workingDirectory $repoRoot
  Assert-True ($viteFailResult.ExitCode -ne 0) "R-LAUNCH-VITE-FAIL-EXIT"
  Assert-True (([string]$viteFailResult.StdErr + [string]$viteFailResult.StdOut).Contains("Vite did not become ready")) "R-LAUNCH-VITE-FAIL-MSG"
  $fakeGwIdentity = Read-ProcessIdentityFile -Path $fakeGatewayIdFile
  Assert-True (Wait-Until { $null -eq (Get-Process -Id $fakeGwIdentity.pid -ErrorAction SilentlyContinue) } 5000) "R-LAUNCH-VITE-FAIL-BACKEND-STOPPED"
  Assert-True (-not (Test-Path -LiteralPath $viteFailState)) "R-LAUNCH-VITE-FAIL-STATE-DELETED"
  Pass "R-LAUNCH-VITE-FAIL-ROLLBACK"

  $tamperedGwIdFile = Join-Path $script:testRoot "tampered-gateway.identity.json"
  $tamperedBackendScript = New-TestScript "fake-backend-tampered.ps1" @(
    'param([string]$Root, [string]$StatePath, [switch]$StartMailpit, [switch]$AllowDatabaseWrites)',
    ('. "' + (Join-Path $scriptRoot "common.ps1") + '"'),
    ('$nodeExe = "' + $node + '"'),
    ('$gwEnv = New-IsolatedProcessEnvironment -Role Gateway -ExecutablePath $nodeExe'),
    ('$gw = Start-IsolatedDetachedProcess -FileName $nodeExe -Arguments (ConvertTo-WindowsCommandLineArgument "' + $fakeGatewayJs + '") -WorkingDirectory $Root -Environment $gwEnv -OutputPath "' + (Join-Path $script:testRoot "tgw.out.log") + '" -ErrorPath "' + (Join-Path $script:testRoot "tgw.err.log") + '" -IdentityPath "' + $tamperedGwIdFile + '"'),
    ('$wrongTime = [DateTimeOffset]::Parse($gw.startTimeUtc).AddSeconds(-3).ToString("o")'),
    ('Save-State $StatePath ([ordered]@{ isolated = $true; reuseBackend = $false; root = $Root; runDir = (Split-Path -Parent $StatePath); tokenFile = $null; services = @(); gateway = [ordered]@{ pid = $gw.pid; startTime = $wrongTime; port = 18171 }; mailpit = $null; createdFrontendEnv = $false })')
  )
  $tamperedState = Join-Path $script:testRoot "vite-fail-tampered.state.json"
  $tamperedResult = Invoke-ScriptFile -scriptPath $launch `
    -arguments @("-AllowDatabaseWrites", "-Root", $viteFailRoot, "-StatePath", $tamperedState, "-BackendScriptPath", $tamperedBackendScript, "-BackendPorts", [string]$freeBackendPort, "-ViteReadyTimeoutSeconds", "2") `
    -workingDirectory $repoRoot
  $tamperedGwIdentity = Read-ProcessIdentityFile -Path $tamperedGwIdFile
  $null = $owned.Add($tamperedGwIdentity)
  Assert-True ($tamperedResult.ExitCode -ne 0) "R-LAUNCH-VITE-RB-FAIL-EXIT"
  Assert-True (([string]$tamperedResult.StdErr + [string]$tamperedResult.StdOut).Contains("rollback could not be verified")) "R-LAUNCH-VITE-RB-FAIL-MSG"
  Assert-True (Test-Path -LiteralPath $tamperedState -PathType Leaf) "R-LAUNCH-VITE-RB-FAIL-STATE-PRESERVED"
  Assert-True (Test-ProcessIdentity -Identity $tamperedGwIdentity) "R-LAUNCH-VITE-RB-FAIL-MISMATCH-KEPT"
  Stop-VerifiedProcessIdentity -Identity $tamperedGwIdentity | Out-Null
  $null = $owned.Remove($tamperedGwIdentity)
  Pass "R-LAUNCH-VITE-ROLLBACK-FAIL-PRESERVES-STATE"

  $nodeScript = Join-Path $script:testRoot "vite-env.js"
  [IO.File]::WriteAllLines($nodeScript, @(
    "const forbidden = ['TEST_SENTINEL','CAMPUS_DB_URL','SPRING_DATASOURCE_URL','PGHOST','JAVA_TOOL_OPTIONS','_JAVA_OPTIONS','JDK_JAVA_OPTIONS','NODE_OPTIONS','CLASSPATH'];",
    "const leaked = forbidden.filter((key) => Object.prototype.hasOwnProperty.call(process.env, key));",
    "process.stdout.write(JSON.stringify({ api: process.env.CAMPUS_API_URL || '', leaked }));"
  ), [Text.UTF8Encoding]::new($false))
  $sentinelNames = @("TEST_SENTINEL", "CAMPUS_DB_URL", "SPRING_DATASOURCE_URL", "PGHOST", "JAVA_TOOL_OPTIONS", "_JAVA_OPTIONS", "JDK_JAVA_OPTIONS", "NODE_OPTIONS", "CLASSPATH")
  $savedEnvironment = @{}
  foreach ($name in $sentinelNames) {
    $savedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, "Process")
    [Environment]::SetEnvironmentVariable($name, "SECRET_PARENT_MARKER", "Process")
  }
  try {
    $viteEnvironment = New-IsolatedProcessEnvironment -Role Vite -ExecutablePath $node
    $viteProbe = Invoke-IsolatedProcess -FileName $node `
      -Arguments (ConvertTo-WindowsCommandLineArgument $nodeScript) `
      -WorkingDirectory $script:testRoot -Environment $viteEnvironment -TimeoutSeconds 10
  } finally {
    foreach ($name in $sentinelNames) {
      [Environment]::SetEnvironmentVariable($name, $savedEnvironment[$name], "Process")
    }
  }
  Assert-True ($viteProbe.ExitCode -eq 0) "R-VITE-PROBE-EXIT"
  $vitePayload = ([string]$viteProbe.StdOut) | ConvertFrom-Json
  Assert-True ($vitePayload.api -ceq "http://127.0.0.1:18171") "R-VITE-PROBE-API"
  Assert-True (@($vitePayload.leaked).Count -eq 0) "R-VITE-PROBE-INHERITANCE"
  Pass "R-VITE-ENV-REAL-ISOLATION"

  $portReservation = New-Object System.Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0)
  $portReservation.Start()
  $healthPort = ([System.Net.IPEndPoint]$portReservation.LocalEndpoint).Port
  $portReservation.Stop()
  $healthReady = Join-Path $script:testRoot "health-ready.txt"
  $healthScript = New-TestScript "health-server.ps1" @(
    '$port = [int]$args[0]',
    '$ready = $args[1]',
    '$listener = New-Object System.Net.Sockets.TcpListener([Net.IPAddress]::Loopback, $port)',
    '$listener.Start()',
    '[IO.File]::WriteAllText($ready, "ready")',
    '$bodies = @(',
    '  ''{"status":"UP"}'','
    '  ''{"status":"DOWN"}'','
    "  '<!doctype html><html><body>vite</body></html>'",
    ')',
    'foreach ($body in $bodies) {',
    '  $client = $listener.AcceptTcpClient()',
    '  $stream = $client.GetStream()',
    '  $reader = New-Object IO.StreamReader($stream, [Text.Encoding]::ASCII, $false, 1024, $true)',
    '  while (($line = $reader.ReadLine()) -ne $null -and $line -ne "") { }',
    '  $type = if ($body.StartsWith("{")) { "application/json" } else { "text/html" }',
    '  $payload = [Text.Encoding]::UTF8.GetBytes($body)',
    '  $header = "HTTP/1.1 200 OK`r`nContent-Type: $type`r`nContent-Length: $($payload.Length)`r`nConnection: close`r`n`r`n"',
    '  $headerBytes = [Text.Encoding]::ASCII.GetBytes($header)',
    '  $stream.Write($headerBytes, 0, $headerBytes.Length)',
    '  $stream.Write($payload, 0, $payload.Length)',
    '  $stream.Flush()',
    '  $client.Close()',
    '}',
    '$listener.Stop()'
  )
  $healthOut = Join-Path $script:testRoot "health.out.log"
  $healthErr = Join-Path $script:testRoot "health.err.log"
  $healthProcess = Start-IsolatedDetachedProcess -FileName $script:powerShell `
    -Arguments ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + (ConvertTo-WindowsCommandLineArgument $healthScript) + " " + $healthPort + " " + (ConvertTo-WindowsCommandLineArgument $healthReady)) `
    -WorkingDirectory $script:testRoot -Environment $baseEnvironment `
    -OutputPath $healthOut -ErrorPath $healthErr
  $null = $owned.Add($healthProcess)
  Assert-True (Wait-Until { Test-Path $healthReady } 5000) "R-SPRING-HEALTH-READY"
  $healthUrl = "http://127.0.0.1:$healthPort/"
  Assert-True (Test-SpringHealth $healthUrl 5) "R-SPRING-HEALTH-UP"
  Assert-True (-not (Test-SpringHealth $healthUrl 5)) "R-SPRING-HEALTH-DOWN"
  Assert-True (-not (Test-SpringHealth $healthUrl 5)) "R-SPRING-HEALTH-HTML"
  if (Test-ProcessIdentity -Identity $healthProcess) {
    Stop-VerifiedProcessIdentity -Identity $healthProcess | Out-Null
  }
  $null = $owned.Remove($healthProcess)
  Pass "R-SPRING-HEALTH-BEHAVIOR"

  Write-Output "SUMMARY passed=$($script:passed) gaps=$($script:gaps) failed=0"
} finally {
  foreach ($identity in @($owned)) {
    try {
      Stop-VerifiedProcessIdentity -Identity $identity | Out-Null
    } catch {
      Write-Output "CLEANUP_GAP pid=$($identity.pid)"
    }
  }
  if ($listener) {
    try { $listener.Stop() } catch { }
  }
  $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
  $resolvedTestRoot = [IO.Path]::GetFullPath($script:testRoot)
  if ($resolvedTestRoot.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase)) {
    Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force -ErrorAction SilentlyContinue
  }
}
