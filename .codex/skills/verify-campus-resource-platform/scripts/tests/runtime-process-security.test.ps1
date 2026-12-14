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
      throw "$id returned an unexpected error: $($_.Exception.Message)"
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
  [string]$workingDirectory,
  [switch]$WaitForOutputHandles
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
  $startParameters = @{
    FilePath = $script:powerShell
    ArgumentList = ($argumentParts -join " ")
    WorkingDirectory = $workingDirectory
    WindowStyle = "Hidden"
    RedirectStandardOutput = $stdout
    RedirectStandardError = $stderr
    PassThru = $true
  }
  if ($WaitForOutputHandles) {
    $startParameters["Wait"] = $true
  }
  $process = Start-Process @startParameters
  if (-not $process.WaitForExit(120000)) {
    try { $process.Kill() } catch { }
    throw "Script invocation timed out."
  }
  $process.WaitForExit()
  $process.Refresh()
  $exitCode = $process.ExitCode
  $process.Dispose()
  return [pscustomobject]@{
    ExitCode = $exitCode
    StdOut = if (Test-Path $stdout) { Get-Content -Raw -Encoding utf8 $stdout } else { "" }
    StdErr = if (Test-Path $stderr) { Get-Content -Raw -Encoding utf8 $stderr } else { "" }
  }
}

function Resolve-TestJdk21 {
  $candidates = New-Object System.Collections.ArrayList
  if (-not [string]::IsNullOrWhiteSpace($env:CAMPUS_JDK21_HOME)) {
    [void]$candidates.Add($env:CAMPUS_JDK21_HOME)
  }
  if (-not [string]::IsNullOrWhiteSpace($env:JAVA_HOME)) {
    [void]$candidates.Add($env:JAVA_HOME)
  }
  foreach ($fixed in @(
    "D:\DevTools\jdk-21",
    "C:\Program Files\Eclipse Adoptium",
    "C:\Program Files\Java",
    "C:\Users\huawei\.jdks"
  )) {
    if (Test-Path -LiteralPath $fixed -PathType Container) {
      if (Test-Path -LiteralPath (Join-Path $fixed "bin\java.exe") -PathType Leaf) {
        [void]$candidates.Add($fixed)
      } else {
        Get-ChildItem -LiteralPath $fixed -Directory -ErrorAction SilentlyContinue |
          Where-Object { $_.Name -match '(?i)jdk-?21' } |
          ForEach-Object { [void]$candidates.Add($_.FullName) }
      }
    }
  }

  $seen = @{}
  foreach ($candidate in $candidates) {
    if ([string]::IsNullOrWhiteSpace($candidate)) {
      continue
    }
    try {
      $resolvedHome = (Resolve-Path -LiteralPath $candidate).Path
      if ($seen.ContainsKey($resolvedHome)) {
        continue
      }
      $seen[$resolvedHome] = $true
      $javac = Join-Path $resolvedHome "bin\javac.exe"
      if (-not (Test-Path -LiteralPath $javac -PathType Leaf)) {
        continue
      }
      $runtime = Resolve-JavaExecutable -JavaHome $resolvedHome
      if ($runtime.MajorVersion -eq 21) {
        return [pscustomobject]@{
          JavaHome = $resolvedHome
          JavaPath = $runtime.ExecutablePath
          JavacPath = (Resolve-Path -LiteralPath $javac).Path
        }
      }
    } catch {
    }
  }
  throw "JDK 21 java.exe and javac.exe are required for the real JVM ownership test."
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
  $jdk21 = Resolve-TestJdk21
  $probeSource = Join-Path $script:testRoot "CampusOwnershipProbe.java"
  [IO.File]::WriteAllLines($probeSource, @(
    'import java.nio.charset.StandardCharsets;',
    'import java.nio.file.Files;',
    'import java.nio.file.Path;',
    '',
    'public final class CampusOwnershipProbe {',
    '  public static void main(String[] args) throws Exception {',
    '    Files.writeString(Path.of(args[0]), Long.toString(ProcessHandle.current().pid()), StandardCharsets.US_ASCII);',
    '    while (true) {',
    '      Thread.sleep(60000L);',
    '    }',
    '  }',
    '}'
  ), [Text.UTF8Encoding]::new($false))
  $probeClasses = Join-Path $script:testRoot "java-probe-classes"
  New-Item -ItemType Directory -Path $probeClasses | Out-Null
  $javacEnvironment = New-IsolatedProcessEnvironment -Role JavaProbe -ExecutablePath $jdk21.JavacPath
  $javacArguments = "-d " + (ConvertTo-WindowsCommandLineArgument $probeClasses) + " " +
    (ConvertTo-WindowsCommandLineArgument $probeSource)
  $compile = Invoke-IsolatedProcess -FileName $jdk21.JavacPath -Arguments $javacArguments `
    -WorkingDirectory $script:testRoot -Environment $javacEnvironment -TimeoutSeconds 30
  if ($compile.ExitCode -ne 0) {
    throw "R-JAVA-PROBE-COMPILE-EXIT failed stdout=$($compile.StdOut) stderr=$($compile.StdErr)"
  }
  Assert-True (Test-Path -LiteralPath (Join-Path $probeClasses "CampusOwnershipProbe.class") -PathType Leaf) "R-JAVA-PROBE-CLASS"
  Pass "R-JAVA-PROBE-COMPILED"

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
      -environment $baseEnvironment -timeoutSeconds 8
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
    'Start-Sleep -Seconds 300'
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
  Assert-True (-not [string]::IsNullOrWhiteSpace($launcher.ownershipMarker)) "R-LAUNCHER-OWNERSHIP-MARKER"
  Assert-True ([CampusProcessOwnership]::OwnershipMarkerExists([string]$launcher.ownershipMarker)) "R-LAUNCHER-OWNERSHIP-LIVE"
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
  Assert-True (Wait-Until { -not [CampusProcessOwnership]::OwnershipMarkerExists([string]$launcher.ownershipMarker) } 5000) "R-LAUNCHER-MARKER-CLEANUP"
  Pass "R-LAUNCHER-STOP"

  $javaRunId = [guid]::NewGuid().ToString("N")
  $javaPidPath = Join-Path $script:testRoot "java-probe.pid"
  $javaArguments = "-cp " + (ConvertTo-WindowsCommandLineArgument $probeClasses) +
    " CampusOwnershipProbe " + (ConvertTo-WindowsCommandLineArgument $javaPidPath)
  $javaEnvironment = New-IsolatedProcessEnvironment -Role JavaProbe -ExecutablePath $jdk21.JavaPath
  $javaProbe = Start-IsolatedDetachedProcess -FileName $jdk21.JavaPath `
    -Arguments $javaArguments -WorkingDirectory $script:testRoot -Environment $javaEnvironment `
    -OutputPath (Join-Path $script:testRoot "java-probe.out.log") `
    -ErrorPath (Join-Path $script:testRoot "java-probe.err.log") `
    -RunId $javaRunId
  $null = $owned.Add($javaProbe)
  Assert-True (Test-ProcessIdentity -Identity $javaProbe) "R-JAVA-LAUNCHER-POST-EXIT-ALIVE"
  Assert-True ([CampusProcessOwnership]::OwnershipMarkerExists([string]$javaProbe.ownershipMarker)) "R-JAVA-OWNERSHIP-MARKER"
  Assert-True ([CampusProcessOwnership]::ProcessIdHoldsOwnershipMarker($javaProbe.pid, [string]$javaProbe.ownershipMarker)) "R-JAVA-PROCESS-HOLDS-HANDLE"
  Assert-True (Wait-Until { Test-Path -LiteralPath $javaPidPath } 10000) "R-JAVA-PID-FILE"
  $javaReportedPid = [int](Get-Content -Raw -Encoding utf8 $javaPidPath).Trim()
  Assert-True ($javaReportedPid -eq $javaProbe.pid) "R-JAVA-REPORTED-PID"
  Pass "R-JAVA-LAUNCHER-PERSISTS-WITH-OWNERSHIP"

  $javaState = New-CampusRunState -Root $script:testRoot -TargetDatabase ([pscustomobject]@{
    Host = "127.0.0.1"; Port = 5432; DatabaseName = "campus_smoke"
  }) -RunId $javaRunId
  $javaState.processes = @(
    (New-CampusRunProcessRecord -Identity $javaProbe -Name "java-probe" -Role "java-probe" `
      -CommandLineMarker "CampusOwnershipProbe runId=$($javaState.runId)")
  )
  $javaStatePath = Join-Path $script:testRoot "java-probe.state.json"
  Save-CampusRunState -StatePath $javaStatePath -State $javaState -ExpectedRepoRoot $script:testRoot
  $javaCleanup = Invoke-ScriptFile -scriptPath (Join-Path $scriptRoot "cleanup.ps1") `
    -arguments @("-Root", $script:testRoot, "-StatePath", $javaStatePath) `
    -workingDirectory $repoRoot -WaitForOutputHandles
  if ($javaCleanup.ExitCode -ne 0) {
    throw "R-JAVA-CLEANUP-EXIT failed code=$($javaCleanup.ExitCode) stdout=$($javaCleanup.StdOut) stderr=$($javaCleanup.StdErr)"
  }
  Assert-True (Wait-Until { $null -eq (Get-Process -Id $javaProbe.pid -ErrorAction SilentlyContinue) } 5000) "R-JAVA-PROCESS-EXIT"
  Assert-True (Wait-Until { -not [CampusProcessOwnership]::OwnershipMarkerExists([string]$javaProbe.ownershipMarker) } 5000) "R-JAVA-EVENT-EXIT"
  Assert-True (-not (Test-Path -LiteralPath $javaStatePath)) "R-JAVA-STATE-REMOVED"
  $null = $owned.Remove($javaProbe)
  Pass "R-JAVA-CLEANUP-EVENT"

  $javaRacePidPath = Join-Path $script:testRoot "java-race.pid"
  $javaRaceIdentityPath = Join-Path $script:testRoot "java-race.identity.json"
  $javaRaceArguments = "-cp " + (ConvertTo-WindowsCommandLineArgument $probeClasses) +
    " CampusOwnershipProbe " + (ConvertTo-WindowsCommandLineArgument $javaRacePidPath)
  Expect-Throws {
    Start-IsolatedDetachedProcess -FileName $jdk21.JavaPath `
      -Arguments $javaRaceArguments -WorkingDirectory $script:testRoot -Environment $javaEnvironment `
      -OutputPath (Join-Path $script:testRoot "java-race.out.log") `
      -ErrorPath (Join-Path $script:testRoot "java-race.err.log") `
      -IdentityPath $javaRaceIdentityPath `
      -LauncherTimeoutSeconds 15 -LauncherPreIdentityDelayMilliseconds 30000
  } "timed out" "R-JAVA-PRE-IDENTITY-TIMEOUT"
  Assert-True (Wait-Until { Test-Path -LiteralPath $javaRacePidPath } 10000) "R-JAVA-PRE-IDENTITY-PID"
  $javaRacePid = [int](Get-Content -Raw -Encoding utf8 $javaRacePidPath).Trim()
  Assert-True (-not (Test-Path -LiteralPath $javaRaceIdentityPath)) "R-JAVA-PRE-IDENTITY-NOT-REGISTERED"
  $javaRaceProcess = Get-Process -Id $javaRacePid -ErrorAction SilentlyContinue
  if ($javaRaceProcess) {
    try {
      $javaRaceIdentity = New-ProcessIdentity -Process $javaRaceProcess
    } finally {
      $javaRaceProcess.Dispose()
    }
    $null = $owned.Add($javaRaceIdentity)
  }
  Assert-True (Wait-Until { $null -eq (Get-Process -Id $javaRacePid -ErrorAction SilentlyContinue) } 5000) "R-JAVA-PRE-IDENTITY-NO-ORPHAN"
  if ($javaRaceProcess) {
    $null = $owned.Remove($javaRaceIdentity)
  }
  Pass "R-JAVA-PRE-IDENTITY-NO-ORPHAN"

  $handoffRunId = [guid]::NewGuid().ToString("N")
  $handoffPidPath = Join-Path $script:testRoot "handoff-java.pid"
  $handoffMarkerPath = Join-Path $script:testRoot "caller-identity.json"
  $handoffStatePath = Join-Path $script:testRoot "handoff-state.json"
  $handoffCallerScript = New-TestScript "handoff-caller.ps1" @(
    'param([string]$CommonPath, [string]$RunId, [string]$JavaPath, [string]$ClassesPath, [string]$PidPath, [string]$MarkerPath)',
    ('. $CommonPath'),
    '$environment = New-IsolatedProcessEnvironment -Role JavaProbe -ExecutablePath $JavaPath',
    '$arguments = "-cp " + (ConvertTo-WindowsCommandLineArgument $ClassesPath) + " CampusOwnershipProbe " + (ConvertTo-WindowsCommandLineArgument $PidPath)',
    '$identity = Start-IsolatedDetachedProcess -FileName $JavaPath -Arguments $arguments -WorkingDirectory (Split-Path -Parent $MarkerPath) -Environment $environment -OutputPath ($MarkerPath + ".out.log") -ErrorPath ($MarkerPath + ".err.log") -RunId $RunId -RepoRoot (Split-Path -Parent $MarkerPath)',
    '[IO.File]::WriteAllText($MarkerPath, ($identity | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))',
    'Start-Sleep -Seconds 300'
  )
  $handoffCallerOut = Join-Path $script:testRoot "handoff-caller.out.log"
  $handoffCallerErr = Join-Path $script:testRoot "handoff-caller.err.log"
  $handoffParts = @(
    "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File",
    (ConvertTo-WindowsCommandLineArgument $handoffCallerScript),
    (ConvertTo-WindowsCommandLineArgument (Join-Path $scriptRoot "common.ps1")),
    (ConvertTo-WindowsCommandLineArgument $handoffRunId),
    (ConvertTo-WindowsCommandLineArgument $jdk21.JavaPath),
    (ConvertTo-WindowsCommandLineArgument $probeClasses),
    (ConvertTo-WindowsCommandLineArgument $handoffPidPath),
    (ConvertTo-WindowsCommandLineArgument $handoffMarkerPath)
  )
  $handoffCaller = Start-Process -FilePath $script:powerShell -ArgumentList ($handoffParts -join " ") `
    -WorkingDirectory $script:testRoot -WindowStyle Hidden -RedirectStandardOutput $handoffCallerOut `
    -RedirectStandardError $handoffCallerErr -PassThru
  Assert-True (Wait-Until { Test-Path -LiteralPath $handoffMarkerPath } 30000) "R-HANDOFF-MARKER"
  $handoffIdentity = Assert-ProcessIdentity -Identity (Get-Content -Raw -Encoding utf8 $handoffMarkerPath | ConvertFrom-Json)
  $null = $owned.Add($handoffIdentity)
  Assert-True (-not $handoffCaller.HasExited) "R-HANDOFF-CALLER-ALIVE"
  $handoffCaller.Kill()
  $handoffCaller.WaitForExit(5000) | Out-Null
  $handoffCaller.Dispose()
  Start-Sleep -Milliseconds 250
  $handoffJava = Get-Process -Id $handoffIdentity.pid -ErrorAction SilentlyContinue
  $handoffRecords = @(Get-CampusHandoffRecords -StatePath $handoffStatePath -ExpectedRepoRoot $script:testRoot)
  $handoffWasAlive = $null -ne $handoffJava
  $hasHandoffRecord = $handoffRecords.Count -gt 0 -or
    (Test-Path -LiteralPath $handoffStatePath -PathType Leaf) -or
    (Test-Path -LiteralPath (Get-CampusRecoveryPath -StatePath $handoffStatePath) -PathType Leaf)
  if ($handoffJava) {
    $handoffJava.Dispose()
  }
  Assert-True ((-not $handoffJava) -or $hasHandoffRecord) "R-HANDOFF-HAS-TRUSTED-RECORD"
  if ($handoffWasAlive) {
    $handoffCleanup = Invoke-ScriptFile -scriptPath (Join-Path $scriptRoot "cleanup.ps1") `
      -arguments @("-Root", $script:testRoot, "-StatePath", $handoffStatePath) `
      -workingDirectory $repoRoot -WaitForOutputHandles
    Assert-True ($handoffCleanup.ExitCode -eq 0) "R-HANDOFF-CLEANUP-EXIT"
    Assert-True (Wait-Until { $null -eq (Get-Process -Id $handoffIdentity.pid -ErrorAction SilentlyContinue) } 5000) "R-HANDOFF-RECOVERED"
    Assert-True (@(Get-CampusHandoffRecords -StatePath $handoffStatePath -ExpectedRepoRoot $script:testRoot).Count -eq 0) "R-HANDOFF-RECORD-CLEANED"
  }
  $null = $owned.Remove($handoffIdentity)
  Pass "R-HANDOFF-CALLER-CRASH-RECOVERABLE"

  $identityGuardScript = New-TestScript "identity-guard.ps1" @('Start-Sleep -Seconds 300')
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

  $cmdExe = Join-Path ([Environment]::GetEnvironmentVariable("SystemRoot", "Process")) "System32\cmd.exe"
  $immediateIdentityPath = Join-Path $script:testRoot "immediate.identity.json"
  Expect-Throws {
    Start-IsolatedDetachedProcess -FileName $cmdExe `
      -Arguments "/d /c exit 0" `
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
    '$identity = [pscustomobject]@{ pid = $process.Id; startTimeUtc = $process.StartTime.ToUniversalTime().ToString("o"); processName = $process.ProcessName; executablePath = $process.MainModule.FileName; unexpected = "MALFORMED" }',
    '[IO.File]::WriteAllText($identityPath, ($identity | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))',
    '[IO.File]::WriteAllText(($identityPath + ".pid"), [string]$process.Id, [Text.UTF8Encoding]::new($false))',
    'Write-Output "MALFORMED_LAUNCHER_RESPONSE"'
  )
  $malformedSleep = New-TestScript "malformed-sleep.ps1" @('Start-Sleep -Seconds 300')
  Expect-Throws {
    Start-IsolatedDetachedProcess -FileName $script:powerShell `
      -Arguments ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + (ConvertTo-WindowsCommandLineArgument $malformedSleep)) `
      -WorkingDirectory $script:testRoot -Environment $baseEnvironment `
      -OutputPath (Join-Path $script:testRoot "malformed.out.log") `
      -ErrorPath (Join-Path $script:testRoot "malformed.err.log") `
      -IdentityPath $malformedIdentityPath -LauncherPath $malformedLauncher
  } "structured identity" "R-LAUNCHER-MALFORMED"
  $malformedChildPid = [int](Get-Content -Raw -Encoding utf8 ($malformedIdentityPath + ".pid")).Trim()
  Assert-True (Wait-Until { $null -eq (Get-Process -Id $malformedChildPid -ErrorAction SilentlyContinue) } 5000) "R-LAUNCHER-MALFORMED-RECOVERY"
  Pass "R-LAUNCHER-MALFORMED-RECOVERY"

  $orphanIdentityPath = Join-Path $script:testRoot "orphan.identity.json"
  $orphanScript = New-TestScript "orphan.ps1" @(
    'Start-Sleep -Seconds 300'
  )
  Expect-Throws {
    Start-IsolatedDetachedProcess -FileName $script:powerShell `
      -Arguments ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + (ConvertTo-WindowsCommandLineArgument $orphanScript)) `
      -WorkingDirectory $script:testRoot -Environment $baseEnvironment `
      -OutputPath (Join-Path $script:testRoot "orphan.out.log") `
      -ErrorPath (Join-Path $script:testRoot "orphan.err.log") `
      -IdentityPath $orphanIdentityPath `
      -LauncherTimeoutSeconds 12 -LauncherPostStartDelayMilliseconds 20000
  } "timed out" "R-LAUNCHER-TIMEOUT"
  Assert-True (Test-Path -LiteralPath $orphanIdentityPath) "R-LAUNCHER-ORPHAN-IDENTITY"
  $orphanIdentity = Read-ProcessIdentityFile -Path $orphanIdentityPath
  Assert-True (Wait-Until { $null -eq (Get-Process -Id $orphanIdentity.pid -ErrorAction SilentlyContinue) } 5000) "R-LAUNCHER-ORPHAN-RECOVERY"
  Pass "R-LAUNCHER-ORPHAN-RECOVERY"

  $registrationPidPath = Join-Path $script:testRoot "registration-fail.pid"
  $registrationIdentityPath = Join-Path $script:testRoot "registration-fail.identity-directory"
  New-Item -ItemType Directory -Path $registrationIdentityPath | Out-Null
  $registrationScript = New-TestScript "registration-fail.ps1" @(
    '[IO.File]::WriteAllText($args[0], [string]$PID)',
    'Start-Sleep -Seconds 300'
  )
  Expect-Throws {
    Start-IsolatedDetachedProcess -FileName $script:powerShell `
      -Arguments ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + (ConvertTo-WindowsCommandLineArgument $registrationScript) + " " + (ConvertTo-WindowsCommandLineArgument $registrationPidPath)) `
      -WorkingDirectory $script:testRoot -Environment $baseEnvironment `
      -OutputPath (Join-Path $script:testRoot "registration-fail.out.log") `
      -ErrorPath (Join-Path $script:testRoot "registration-fail.err.log") `
      -IdentityPath $registrationIdentityPath -LauncherPreIdentityDelayMilliseconds 10000
  } "launcher failed" "R-LAUNCHER-IDENTITY-REGISTRATION-FAIL"
  Assert-True (Wait-Until { Test-Path -LiteralPath $registrationPidPath } 3000) "R-LAUNCHER-REGISTRATION-PID"
  $registrationPid = [int](Get-Content -Raw -Encoding utf8 $registrationPidPath).Trim()
  Assert-True (Wait-Until { $null -eq (Get-Process -Id $registrationPid -ErrorAction SilentlyContinue) } 5000) "R-LAUNCHER-REGISTRATION-ROLLBACK"
  Pass "R-LAUNCHER-IDENTITY-REGISTRATION-FAIL"

  $sleepScript = New-TestScript "rollback-sleep.ps1" @('Start-Sleep -Seconds 300')
  $rollbackRunId = [guid]::NewGuid().ToString("N")
  $rollbackIdentities = @()
  foreach ($index in 1..3) {
    $identity = Start-IsolatedDetachedProcess -FileName $script:powerShell `
      -Arguments ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + (ConvertTo-WindowsCommandLineArgument $sleepScript)) `
      -WorkingDirectory $script:testRoot -Environment $baseEnvironment `
      -OutputPath (Join-Path $script:testRoot "rollback-$index.out.log") `
      -ErrorPath (Join-Path $script:testRoot "rollback-$index.err.log") `
      -RunId $rollbackRunId
    $null = $owned.Add($identity)
    $rollbackIdentities += $identity
  }
  $rollbackStatePath = Join-Path $script:testRoot "rollback-success.state.json"
  $rollbackState = New-CampusRunState -Root $script:testRoot -TargetDatabase ([pscustomobject]@{
    Host = "127.0.0.1"; Port = 5432; DatabaseName = "campus_smoke"
  }) -RunId $rollbackRunId
  foreach ($identity in $rollbackIdentities) {
    $rollbackState.processes = @($rollbackState.processes) +
      (New-CampusRunProcessRecord -Identity $identity -Name "rollback" -Role "test" `
        -CommandLineMarker "rollback-test runId=$($rollbackState.runId)")
  }
  Save-CampusRunState -StatePath $rollbackStatePath -State $rollbackState -ExpectedRepoRoot $script:testRoot
  Assert-True (Test-Path -LiteralPath $rollbackStatePath -PathType Leaf) "R-ROLLBACK-STATE-CREATED"
  $rollbackOutcome = Invoke-CampusStartupRollback -StatePath $rollbackStatePath `
    -State $rollbackState -Identities $rollbackIdentities
  Assert-True $rollbackOutcome.Succeeded "R-ROLLBACK-OUTCOME"
  Assert-True $rollbackOutcome.StateRemoved "R-ROLLBACK-STATE-REMOVED"
  Assert-True (-not (Test-Path -LiteralPath $rollbackStatePath)) "R-ROLLBACK-STATE-DELETED"
  $rollbackResults = @($rollbackOutcome.Stopped | Where-Object { $_.Record })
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

  $saveFailRunId = [guid]::NewGuid().ToString("N")
  $saveFailProcess = Start-IsolatedDetachedProcess -FileName $script:powerShell `
    -Arguments ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + (ConvertTo-WindowsCommandLineArgument $sleepScript)) `
    -WorkingDirectory $script:testRoot -Environment $baseEnvironment `
    -OutputPath (Join-Path $script:testRoot "save-fail.out.log") `
    -ErrorPath (Join-Path $script:testRoot "save-fail.err.log") `
    -RunId $saveFailRunId
  $null = $owned.Add($saveFailProcess)
  $saveFailState = New-CampusRunState -Root $script:testRoot -TargetDatabase ([pscustomobject]@{
    Host = "127.0.0.1"; Port = 5432; DatabaseName = "campus_smoke"
  }) -RunId $saveFailRunId
  $saveFailState.processes = @(
    (New-CampusRunProcessRecord -Identity $saveFailProcess -Name "save-fail" -Role "test" `
      -CommandLineMarker "save-failure runId=$($saveFailState.runId)")
  )
  $saveFailStatePath = Join-Path $script:testRoot "save-failure.state.json"
  Save-CampusRunState -StatePath $saveFailStatePath -State $saveFailState -ExpectedRepoRoot $script:testRoot
  $lockedState = New-Object IO.FileStream($saveFailStatePath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::None)
  try {
    $saveFailureRollback = Invoke-CampusStartupRollback -StatePath $saveFailStatePath `
      -State $saveFailState -Identities @($saveFailProcess)
  } finally {
    $lockedState.Dispose()
  }
  Assert-True (-not $saveFailureRollback.Succeeded) "R-ROLLBACK-SAVE-FAIL-FLAG"
  Assert-True (Test-Path -LiteralPath (Get-CampusRecoveryPath -StatePath $saveFailStatePath)) "R-ROLLBACK-SAVE-FAIL-RECOVERY"
  Assert-True ($null -eq (Get-Process -Id $saveFailProcess.pid -ErrorAction SilentlyContinue)) "R-ROLLBACK-SAVE-FAIL-STOPPED"
  $null = $owned.Remove($saveFailProcess)
  Remove-CampusStateFiles -StatePath $saveFailStatePath | Out-Null
  Pass "R-ROLLBACK-SAVE-FAILURE-RECOVERY"

  $preservedRunId = [guid]::NewGuid().ToString("N")
  $preservedStatePath = Join-Path $script:testRoot "rollback-failure.state.json"
  $failProc1 = Start-IsolatedDetachedProcess -FileName $script:powerShell `
    -Arguments ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + (ConvertTo-WindowsCommandLineArgument $sleepScript)) `
    -WorkingDirectory $script:testRoot -Environment $baseEnvironment `
    -OutputPath (Join-Path $script:testRoot "rb-fail-1.out.log") `
    -ErrorPath (Join-Path $script:testRoot "rb-fail-1.err.log") `
    -RunId $preservedRunId
  $null = $owned.Add($failProc1)
  $failProc2 = Start-IsolatedDetachedProcess -FileName $script:powerShell `
    -Arguments ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + (ConvertTo-WindowsCommandLineArgument $sleepScript)) `
    -WorkingDirectory $script:testRoot -Environment $baseEnvironment `
    -OutputPath (Join-Path $script:testRoot "rb-fail-2.out.log") `
    -ErrorPath (Join-Path $script:testRoot "rb-fail-2.err.log") `
    -RunId $preservedRunId
  $null = $owned.Add($failProc2)
  $tamperedProc1 = $failProc1 | Select-Object *
  $tamperedProc1.startTimeUtc = [DateTimeOffset]::Parse($failProc1.startTimeUtc).AddSeconds(-2).ToString("o")
  $preservedState = New-CampusRunState -Root $script:testRoot -TargetDatabase ([pscustomobject]@{
    Host = "127.0.0.1"; Port = 5432; DatabaseName = "campus_smoke"
  }) -RunId $preservedRunId
  $preservedState.processes = @(
    (New-CampusRunProcessRecord -Identity $tamperedProc1 -Name "tampered" -Role "test" `
      -CommandLineMarker "rollback-failure runId=$($preservedState.runId)"),
    (New-CampusRunProcessRecord -Identity $failProc2 -Name "valid" -Role "test" `
      -CommandLineMarker "rollback-failure runId=$($preservedState.runId)")
  )
  Save-CampusRunState -StatePath $preservedStatePath -State $preservedState -ExpectedRepoRoot $script:testRoot
  $failedOutcome = Invoke-CampusStartupRollback -StatePath $preservedStatePath `
    -State $preservedState -Identities @($tamperedProc1, $failProc2)
  Assert-True (-not $failedOutcome.Succeeded) "R-ROLLBACK-FAIL-FLAG"
  Assert-True (-not $failedOutcome.StateRemoved) "R-ROLLBACK-FAIL-STATE-FLAG"
  Assert-True (Test-Path -LiteralPath $preservedStatePath -PathType Leaf) "R-ROLLBACK-FAIL-STATE-PRESERVED"
  Assert-True ($failedOutcome.RemainingIdentities.Count -eq 2) "R-ROLLBACK-FAIL-REMAINING"
  Assert-True (Test-Path -LiteralPath (Get-CampusRecoveryPath -StatePath $preservedStatePath)) "R-ROLLBACK-FAIL-RECOVERY"
  Assert-True (Test-ProcessIdentity -Identity $failProc2) "R-ROLLBACK-FAIL-VALID-PRESERVED"
  Assert-True (Test-ProcessIdentity -Identity $failProc1) "R-ROLLBACK-FAIL-MISMATCH-PRESERVED"
  Stop-VerifiedProcessIdentity -Identity $failProc1 | Out-Null
  Stop-VerifiedProcessIdentity -Identity $failProc2 | Out-Null
  $null = $owned.Remove($failProc1)
  $null = $owned.Remove($failProc2)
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
      $portResult = Invoke-ScriptFile -scriptPath $launch -arguments @(
        "-AllowDatabaseWrites", "-StatePath", (Join-Path $script:testRoot "launch-port.state.json")
      ) -workingDirectory $repoRoot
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
    'param([string]$Root, [string]$StatePath, [switch]$StartMailpit, [switch]$AllowDatabaseWrites, [string]$RunId)',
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
  $fakeVitePidPath = Join-Path $script:testRoot "fake-vite.pid"
  $fakeVitePidLiteral = $fakeVitePidPath | ConvertTo-Json -Compress
  [IO.File]::WriteAllText(
    (Join-Path $viteFailRoot "frontend/node_modules/vite/bin/vite.js"),
    "require('fs').writeFileSync($fakeVitePidLiteral, String(process.pid)); setTimeout(() => {}, 3600000);"
  )
  $fakeGatewayJs = Join-Path $script:testRoot "fake-gateway.js"
  [IO.File]::WriteAllText($fakeGatewayJs, "setTimeout(() => {}, 3600000);")
  $fakeGatewayIdFile = Join-Path $script:testRoot "fake-gateway.identity.json"
  $fakeBackendScript = New-TestScript "fake-backend-ok.ps1" @(
    'param([string]$Root, [string]$StatePath, [switch]$StartMailpit, [switch]$AllowDatabaseWrites, [string]$RunId)',
    ('. "' + (Join-Path $scriptRoot "common.ps1") + '"'),
    ('$nodeExe = "' + $node + '"'),
    ('$gwEnv = New-IsolatedProcessEnvironment -Role Gateway -ExecutablePath $nodeExe'),
    ('$gw = Start-IsolatedDetachedProcess -FileName $nodeExe -Arguments (ConvertTo-WindowsCommandLineArgument "' + $fakeGatewayJs + '") -WorkingDirectory $Root -Environment $gwEnv -OutputPath "' + (Join-Path $script:testRoot "fgw.out.log") + '" -ErrorPath "' + (Join-Path $script:testRoot "fgw.err.log") + '" -IdentityPath "' + $fakeGatewayIdFile + '" -RunId $RunId'),
    ('$state = New-CampusRunState -Root $Root -TargetDatabase ([pscustomobject]@{ Host = "127.0.0.1"; Port = 5432; DatabaseName = "campus_smoke" }) -RunId $RunId'),
    ('$state.processes = @((New-CampusRunProcessRecord -Identity $gw -Name "gateway" -Role "gateway" -Port 18171 -CommandLineMarker "fake-gateway runId=$RunId"))'),
    ('Save-CampusRunState -StatePath $StatePath -State $state -ExpectedRepoRoot $Root')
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
  Assert-True (Wait-Until { Test-Path -LiteralPath $fakeVitePidPath } 5000) "R-LAUNCH-VITE-FAIL-PID"
  $fakeVitePid = [int](Get-Content -Raw -Encoding utf8 $fakeVitePidPath).Trim()
  $fakeViteProcess = Get-Process -Id $fakeVitePid -ErrorAction SilentlyContinue
  if ($fakeViteProcess) {
    try {
      $fakeViteIdentity = New-ProcessIdentity -Process $fakeViteProcess
    } finally {
      $fakeViteProcess.Dispose()
    }
    $null = $owned.Add($fakeViteIdentity)
  }
  Assert-True (Wait-Until { $null -eq (Get-Process -Id $fakeVitePid -ErrorAction SilentlyContinue) } 5000) "R-LAUNCH-VITE-FAIL-VITE-STOPPED"
  if ($fakeViteProcess) {
    $null = $owned.Remove($fakeViteIdentity)
  }
  Assert-True (-not (Test-Path -LiteralPath $viteFailState)) "R-LAUNCH-VITE-FAIL-STATE-DELETED"
  Pass "R-LAUNCH-VITE-FAIL-ROLLBACK"

  $tamperedGwIdFile = Join-Path $script:testRoot "tampered-gateway.identity.json"
  $tamperedBackendScript = New-TestScript "fake-backend-tampered.ps1" @(
    'param([string]$Root, [string]$StatePath, [switch]$StartMailpit, [switch]$AllowDatabaseWrites, [string]$RunId)',
    ('. "' + (Join-Path $scriptRoot "common.ps1") + '"'),
    ('$nodeExe = "' + $node + '"'),
    ('$gwEnv = New-IsolatedProcessEnvironment -Role Gateway -ExecutablePath $nodeExe'),
    ('$gw = Start-IsolatedDetachedProcess -FileName $nodeExe -Arguments (ConvertTo-WindowsCommandLineArgument "' + $fakeGatewayJs + '") -WorkingDirectory $Root -Environment $gwEnv -OutputPath "' + (Join-Path $script:testRoot "tgw.out.log") + '" -ErrorPath "' + (Join-Path $script:testRoot "tgw.err.log") + '" -IdentityPath "' + $tamperedGwIdFile + '" -RunId $RunId'),
    ('$state = New-CampusRunState -Root $Root -TargetDatabase ([pscustomobject]@{ Host = "127.0.0.1"; Port = 5432; DatabaseName = "campus_smoke" }) -RunId $RunId'),
    ('$record = New-CampusRunProcessRecord -Identity $gw -Name "gateway" -Role "gateway" -Port 18171 -CommandLineMarker "tampered-gateway runId=$RunId"'),
    ('$record.startTimeUtc = [DateTimeOffset]::Parse($gw.startTimeUtc).AddSeconds(-3).ToString("o")'),
    ('$state.processes = @($record)'),
    ('Save-CampusRunState -StatePath $StatePath -State $state -ExpectedRepoRoot $Root')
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
  $tamperedLoaded = Read-CampusRunState -StatePath $tamperedState -ExpectedRepoRoot $viteFailRoot
  $viteRecord = @($tamperedLoaded.processes | Where-Object { $_.role -eq "vite" })[0]
  $tamperedViteIdentity = Assert-ProcessIdentity -Identity ([pscustomobject]@{
    pid = $viteRecord.pid
    startTimeUtc = $viteRecord.startTimeUtc
    processName = (Split-Path -Leaf ([string]$viteRecord.executablePath)) -replace '\.exe$', ''
    executablePath = $viteRecord.executablePath
    ownershipMarker = $viteRecord.ownershipMarker
  })
  $null = $owned.Add($tamperedViteIdentity)
  Stop-VerifiedProcessIdentity -Identity $tamperedViteIdentity | Out-Null
  $null = $owned.Remove($tamperedViteIdentity)
  Remove-CampusStateFiles -StatePath $tamperedState | Out-Null
  $tamperedVitePid = [int](Get-Content -Raw -Encoding utf8 $fakeVitePidPath).Trim()
  Assert-True (Wait-Until { $null -eq (Get-Process -Id $tamperedVitePid -ErrorAction SilentlyContinue) } 5000) "R-LAUNCH-VITE-RB-FAIL-VITE-STOPPED"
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
    '  $json = $body.StartsWith("{")',
    '  $type = if ($json) { "application/json" } else { "text/html" }',
    '  $payload = [Text.Encoding]::UTF8.GetBytes($body)',
    '  if ($json) {',
    '    $header = "HTTP/1.1 200 OK`r`nContent-Type: $type`r`nTransfer-Encoding: chunked`r`nConnection: close`r`n`r`n"',
    '    $wireBody = [Text.Encoding]::ASCII.GetBytes(($payload.Length.ToString("x") + "`r`n" + $body + "`r`n0`r`n`r`n"))',
    '  } else {',
    '    $header = "HTTP/1.1 200 OK`r`nContent-Type: $type`r`nContent-Length: $($payload.Length)`r`nConnection: close`r`n`r`n"',
    '    $wireBody = $payload',
    '  }',
    '  $headerBytes = [Text.Encoding]::ASCII.GetBytes($header)',
    '  $stream.Write($headerBytes, 0, $headerBytes.Length)',
    '  $stream.Write($wireBody, 0, $wireBody.Length)',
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
