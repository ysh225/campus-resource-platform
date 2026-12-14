$ErrorActionPreference = "Stop"
. (Join-Path (Split-Path -Parent $PSScriptRoot) "common.ps1")
. (Join-Path (Split-Path -Parent $PSScriptRoot) "fixture-state.ps1")

$script:passed = 0
function Pass([string]$id) {
  $script:passed++
  Write-Output "PASS $id"
}

function Assert-Throws([string]$id, [scriptblock]$action, [string]$expectedSubstring) {
  $threw = $false
  $msg = ""
  try {
    & $action
  } catch {
    $threw = $true
    $msg = $_.Exception.Message
  }
  if (-not $threw) {
    throw "$id expected failure"
  }
  if ($expectedSubstring -and -not $msg.Contains($expectedSubstring)) {
    throw "$id unexpected error: $msg"
  }
  Pass $id
}

$testRoot = Join-Path ([IO.Path]::GetTempPath()) ("campus-fault-sec-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force -Path $testRoot | Out-Null
$faultScript = Join-Path (Split-Path -Parent $PSScriptRoot) "fault-seat.ps1"

function Invoke-FaultCli([string[]]$ArgsList) {
  $prev = $ErrorActionPreference
  $ErrorActionPreference = "Continue"
  try {
    $out = & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $faultScript @ArgsList 2>&1
    $code = $LASTEXITCODE
  } finally {
    $ErrorActionPreference = $prev
  }
  return [pscustomobject]@{ ExitCode = $code; Output = (($out | ForEach-Object { [string]$_ }) -join "`n") }
}

$siblingIdentity = $null
$seatIdentity = $null
$foreignProc = $null

try {
  $runId = [guid]::NewGuid().ToString("N")
  $otherRunId = [guid]::NewGuid().ToString("N")
  $statePath = Join-Path $testRoot "state.json"
  $target = [pscustomobject]@{ Host = "127.0.0.1"; Port = 5432; DatabaseName = "campus_smoke" }

  # 1. DPAPI mesh token round-trip, ciphertext check, wrong-runId fail-closed, and cleanup removal
  $secretToken = "mesh-" + [guid]::NewGuid().ToString("N") + [guid]::NewGuid().ToString("N")
  Assert-Throws "FI-MESH-MISSING" {
    [void](Read-CampusMeshToken -StatePath $statePath -RunId $runId)
  } "Missing verification mesh token"
  Save-CampusMeshToken -StatePath $statePath -RunId $runId -Token $secretToken
  $meshPath = Get-CampusMeshTokenPath -StatePath $statePath
  if (-not (Test-Path -LiteralPath $meshPath -PathType Leaf)) {
    throw "FI-MESH-SAVE missing file"
  }
  $rawText = [Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes($meshPath))
  if ($rawText.Contains($secretToken)) {
    throw "FI-MESH-DPAPI plaintext secret leaked on disk"
  }
  $roundTrip = Read-CampusMeshToken -StatePath $statePath -RunId $runId
  if ($roundTrip -cne $secretToken) {
    throw "FI-MESH-READ mismatch"
  }
  Pass "FI-MESH-DPAPI-ROUNDTRIP-NO-PLAINTEXT"

  $meshBackup = $meshPath + ".test-backup"
  Move-Item -LiteralPath $meshPath -Destination $meshBackup
  [IO.File]::WriteAllBytes($meshPath, [byte[]](1,2,3,4,5))
  Assert-Throws "FI-MESH-CORRUPT" {
    [void](Read-CampusMeshToken -StatePath $statePath -RunId $runId)
  } "Unable to read trusted verification mesh token"
  Remove-Item -LiteralPath $meshPath -Force
  Move-Item -LiteralPath $meshBackup -Destination $meshPath

  Assert-Throws "FI-MESH-ORPHAN-BLOCKS-NEW-RUN" {
    Assert-CampusStatePathAvailable -StatePath $statePath
  } "verification mesh token"

  Assert-Throws "FI-MESH-WRONG-RUNID" {
    [void](Read-CampusMeshToken -StatePath $statePath -RunId $otherRunId)
  } "Unable to read trusted verification mesh token"

  $removed = Remove-CampusStateFiles -StatePath $statePath -State $null
  if (-not $removed -or (Test-Path -LiteralPath $meshPath -PathType Leaf)) {
    throw "FI-MESH-CLEANUP did not remove mesh file"
  }
  Pass "FI-MESH-CLEANUP-REMOVED"

  # 2. Inspect must reject a ticket that is not owned by the active Fixture run.
  [IO.File]::WriteAllLines((Join-Path $testRoot ".env.local"), @(
    "CAMPUS_SMOKE_DB_URL=jdbc:postgresql://127.0.0.1:5432/campus_smoke",
    "CAMPUS_SMOKE_DB_USER=campus_smoke",
    "CAMPUS_SMOKE_DB_PASSWORD=SMOKE_PASSWORD_MARKER"
  ), [Text.UTF8Encoding]::new($false))
  $fakePsql = Join-Path $testRoot "psql.exe"
  $fakePsqlSource = @'
using System;
public static class FakePsql {
    public static int Main(string[] args) {
        string query = "";
        for (int i = 0; i + 1 < args.Length; i++) {
            if (args[i] == "-c") { query = args[i + 1]; break; }
        }
        if (query.Contains("current_database()")) {
            Console.Write("campus_smoke|127.0.0.1|5432");
        } else {
            Console.Write("{\"owned\":false,\"orderStatus\":null,\"reference\":null,\"stepCount\":0,\"stepActions\":[],\"commandCount\":0,\"pendingCommandCount\":0,\"startCommandExists\":false,\"startCommandCompleted\":false,\"repairBlockCount\":0,\"repairBlockReleased\":false,\"cancelledReservationCount\":0}");
        }
        return 0;
    }
}
'@
  Add-Type -TypeDefinition $fakePsqlSource -OutputAssembly $fakePsql -OutputType ConsoleApplication
  $previousPsql = $env:CAMPUS_PSQL
  $env:CAMPUS_PSQL = $fakePsql
  try {
    $inspectRunId = [guid]::NewGuid().ToString("N")
    $inspectStatePath = Join-Path $testRoot "inspect-state.json"
    $inspectTarget = [pscustomobject]@{ Host = "127.0.0.1"; Port = 5432; DatabaseName = "campus_smoke" }
    $inspectPlan = New-CampusFixturePlan -RunId $inspectRunId -Root $testRoot -TargetDatabase $inspectTarget
    $inspectFixture = New-CampusFixtureManifest -Plan $inspectPlan -Lifecycle "READY" -Succeeded $true
    Write-CampusFixtureManifest -Path (Get-CampusFixtureManifestPath -StatePath $inspectStatePath) `
      -Manifest $inspectFixture
    $inspectState = New-CampusRunState -Root $testRoot -TargetDatabase $inspectTarget -RunId $inspectRunId
    Save-CampusRunState -StatePath $inspectStatePath -State $inspectState -ExpectedRepoRoot $testRoot
    $inspectTicket = [guid]::NewGuid().ToString("D")
    $inspectResult = Invoke-FaultCli @(
      "-Action", "Inspect",
      "-Root", $testRoot,
      "-StatePath", $inspectStatePath,
      "-ExpectedRunId", $inspectRunId,
      "-TicketId", $inspectTicket
    )
    if ($inspectResult.ExitCode -eq 0 -or
        -not $inspectResult.Output.Contains("not owned by the active verification run")) {
      throw "FI-INSPECT-REJECTS-FOREIGN-TICKET failed: $($inspectResult.Output)"
    }
    Pass "FI-INSPECT-REJECTS-FOREIGN-TICKET"
    Remove-Item -LiteralPath (Get-CampusFixtureManifestPath -StatePath $inspectStatePath) -Force
    Remove-Item -LiteralPath $inspectStatePath -Force
  } finally {
    if ($null -eq $previousPsql) {
      Remove-Item Env:CAMPUS_PSQL -ErrorAction SilentlyContinue
    } else {
      $env:CAMPUS_PSQL = $previousPsql
    }
  }

  # 3. Spawn two real owned harmless processes ("seat" and sibling "repair") + one unowned foreign process
  $psExe = (Get-Command powershell.exe -CommandType Application -ErrorAction Stop).Source
  $sleepScript = Join-Path $testRoot "sleep-probe.ps1"
  [IO.File]::WriteAllText($sleepScript, "Start-Sleep -Seconds 90`n", [Text.UTF8Encoding]::new($false))
  $childEnv = New-CampusSystemEnvironment -ExecutablePath $psExe
  $childArgs = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + (ConvertTo-WindowsCommandLineArgument $sleepScript)

  $seatIdentity = Start-IsolatedDetachedProcess -FileName $psExe -Arguments $childArgs `
    -WorkingDirectory $testRoot -Environment $childEnv `
    -OutputPath (Join-Path $testRoot "seat.out.log") -ErrorPath (Join-Path $testRoot "seat.err.log") `
    -RunId $runId -RepoRoot $testRoot
  $siblingIdentity = Start-IsolatedDetachedProcess -FileName $psExe -Arguments $childArgs `
    -WorkingDirectory $testRoot -Environment $childEnv `
    -OutputPath (Join-Path $testRoot "repair.out.log") -ErrorPath (Join-Path $testRoot "repair.err.log") `
    -RunId $runId -RepoRoot $testRoot

  $state = New-CampusRunState -Root $testRoot -TargetDatabase $target -RunId $runId
  $state.processes = @(
    (New-CampusRunProcessRecord -Identity $seatIdentity -Name "seat" -Role "seat" -Port 8092 -CommandLineMarker "probe=seat runId=$runId"),
    (New-CampusRunProcessRecord -Identity $siblingIdentity -Name "repair" -Role "repair" -Port 8094 -CommandLineMarker "probe=repair runId=$runId")
  )
  Save-CampusRunState -StatePath $statePath -State $state -ExpectedRepoRoot $testRoot
  Remove-CampusHandoffIdentityFile -Identity $seatIdentity
  Remove-CampusHandoffIdentityFile -Identity $siblingIdentity

  # 3. Missing -AllowFaultInjection MUST fail closed and leave seat alive
  $res = Invoke-FaultCli @("-Action", "Stop", "-Root", $testRoot, "-StatePath", $statePath, "-ExpectedRunId", $runId)
  if ($res.ExitCode -eq 0 -or -not $res.Output.Contains("AllowFaultInjection") -or -not (Get-Process -Id $seatIdentity.pid -ErrorAction SilentlyContinue)) {
    throw "FI-AUTH-GATE failed: $($res.Output)"
  }
  Pass "FI-STOP-REQUIRES-ALLOW-FAULT-INJECTION"

  # 4. Mismatched ExpectedRunId MUST fail closed and leave seat alive
  $res = Invoke-FaultCli @("-Action", "Stop", "-Root", $testRoot, "-StatePath", $statePath, "-ExpectedRunId", $otherRunId, "-AllowFaultInjection")
  if ($res.ExitCode -eq 0 -or -not $res.Output.Contains("another run") -or -not (Get-Process -Id $seatIdentity.pid -ErrorAction SilentlyContinue)) {
    throw "FI-RUNID-GATE failed: $($res.Output)"
  }
  Pass "FI-STOP-REJECTS-WRONG-RUNID"

  # 5. Foreign worktree root MUST fail closed
  $foreignRoot = Join-Path $testRoot "other-worktree"
  New-Item -ItemType Directory -Force -Path $foreignRoot | Out-Null
  $res = Invoke-FaultCli @("-Action", "Stop", "-Root", $foreignRoot, "-StatePath", $statePath, "-ExpectedRunId", $runId, "-AllowFaultInjection")
  if ($res.ExitCode -eq 0 -or -not (Get-Process -Id $seatIdentity.pid -ErrorAction SilentlyContinue)) {
    throw "FI-FOREIGN-ROOT failed: $($res.Output)"
  }
  Pass "FI-STOP-REJECTS-FOREIGN-WORKTREE"

  # 6. Foreign unowned process written into a separate tampered state MUST NOT be killed
  $foreignProc = Start-Process -FilePath $psExe -ArgumentList $childArgs -WindowStyle Hidden -PassThru
  Start-Sleep -Milliseconds 300
  $foreignId = New-ProcessIdentity -Process $foreignProc
  $tamperedStatePath = Join-Path $testRoot "tampered-state.json"
  $tamperedState = New-CampusRunState -Root $testRoot -TargetDatabase $target -RunId $runId
  $fakeMarker = "event:Local\CampusVerifyOwned_${runId}_" + ([guid]::NewGuid().ToString("N"))
  $tamperedState.processes = @(
    [ordered]@{
      name = "seat"
      role = "seat"
      port = 8092
      pid = $foreignId.pid
      startTimeUtc = $foreignId.startTimeUtc
      executablePath = $foreignId.executablePath
      ownershipMarker = $fakeMarker
      commandLineMarker = "forged=seat"
      ownedByRun = $true
    }
  )
  Save-CampusRunState -StatePath $tamperedStatePath -State $tamperedState -ExpectedRepoRoot $testRoot
  $res = Invoke-FaultCli @("-Action", "Stop", "-Root", $testRoot, "-StatePath", $tamperedStatePath, "-ExpectedRunId", $runId, "-AllowFaultInjection")
  $foreignStillAlive = [bool](Get-Process -Id $foreignProc.Id -ErrorAction SilentlyContinue)
  if ($res.ExitCode -eq 0 -or -not $foreignStillAlive) {
    throw "FI-FORGED-OWNERSHIP failed: exit=$($res.ExitCode) alive=$foreignStillAlive out=$($res.Output)"
  }
  Pass "FI-STOP-REFUSES-UNOWNED-PROCESS"

  # 7. Valid authorized Stop terminates ONLY owned seat, updates state.json, and keeps sibling repair alive
  $res = Invoke-FaultCli @("-Action", "Stop", "-Root", $testRoot, "-StatePath", $statePath, "-ExpectedRunId", $runId, "-AllowFaultInjection")
  if ($res.ExitCode -ne 0) {
    throw "FI-VALID-STOP failed: $($res.Output)"
  }
  $stopJson = $res.Output | ConvertFrom-Json
  $seatAlive = [bool](Get-Process -Id $seatIdentity.pid -ErrorAction SilentlyContinue)
  $siblingAlive = [bool](Get-Process -Id $siblingIdentity.pid -ErrorAction SilentlyContinue)
  $updatedState = Read-CampusRunState -StatePath $statePath -ExpectedRepoRoot $testRoot
  if ($seatAlive -or -not $siblingAlive -or
      [int]$stopJson.stoppedPid -ne [int]$seatIdentity.pid -or
      @($updatedState.processes).Count -ne 1 -or
      [string]$updatedState.processes[0].name -cne "repair") {
    throw "FI-VALID-STOP state mismatch: seatAlive=$seatAlive siblingAlive=$siblingAlive count=$(@($updatedState.processes).Count)"
  }
  $seatIdentity = $null
  Pass "FI-STOP-ONLY-OWNED-SEAT-PRESERVES-SIBLING"

  # 8. Start without -AllowDatabaseWrites MUST fail closed
  $res = Invoke-FaultCli @("-Action", "Start", "-Root", $testRoot, "-StatePath", $statePath, "-ExpectedRunId", $runId, "-AllowFaultInjection")
  if ($res.ExitCode -eq 0 -or -not $res.Output.Contains("AllowDatabaseWrites")) {
    throw "FI-START-DB-GATE failed: $($res.Output)"
  }
  Pass "FI-START-REQUIRES-ALLOW-DATABASE-WRITES"

  # 9. Final cleanup stops remaining sibling cleanly and removes state + mesh
  $finalState = Read-CampusRunState -StatePath $statePath -ExpectedRepoRoot $testRoot
  $cleanup = Invoke-CampusStateCleanup -StatePath $statePath -State $finalState
  if (-not $cleanup.Succeeded -or (Test-Path -LiteralPath $statePath)) {
    throw "FI-FINAL-CLEANUP failed"
  }
  $siblingIdentity = $null
  Pass "FI-CLEANUP-AFTER-FAULT-STOP"

  Write-Output "SUMMARY passed=$($script:passed) failed=0"
} finally {
  if ($foreignProc) {
    try { if (-not $foreignProc.HasExited) { $foreignProc.Kill() } } catch { }
    try { $foreignProc.Dispose() } catch { }
  }
  foreach ($id in @($seatIdentity, $siblingIdentity)) {
    if ($id) {
      try {
        $p = Get-Process -Id $id.pid -ErrorAction SilentlyContinue
        if ($p) { $p.Kill(); $p.Dispose() }
      } catch { }
    }
  }
  $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
  $resolvedTestRoot = [IO.Path]::GetFullPath($testRoot)
  if ($resolvedTestRoot.StartsWith($tempRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
    Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force -ErrorAction SilentlyContinue
  }
}
