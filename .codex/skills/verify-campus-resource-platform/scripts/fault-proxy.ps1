[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)]
  [ValidateSet("Enable", "Disable", "Inspect")]
  [string]$Action,
  [Parameter(Mandatory = $true)]
  [string]$StatePath,
  [Parameter(Mandatory = $true)]
  [string]$ExpectedRunId,
  [string]$Root,
  [string]$TicketId,
  [string]$OutputJsonPath,
  [switch]$AllowFaultInjection,
  [switch]$AllowDatabaseWrites
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "common.ps1")
. (Join-Path $PSScriptRoot "fixture-state.ps1")

function ConvertTo-CampusProxySqlLiteral {
  param([string]$Value)
  return "'" + $Value.Replace("'", "''") + "'"
}

function Resolve-CampusPsqlPath {
  if ($env:CAMPUS_PSQL) {
    if (Test-Path -LiteralPath $env:CAMPUS_PSQL -PathType Leaf) {
      return (Resolve-Path -LiteralPath $env:CAMPUS_PSQL).Path
    }
    throw "The configured psql executable is invalid."
  }
  $cmd = Get-Command psql.exe -CommandType Application -ErrorAction SilentlyContinue
  if ($cmd) { return $cmd.Source }
  throw "psql.exe is required for database identity verification."
}

function Assert-CampusSmokeDbIdentity {
  param(
    [Parameter(Mandatory = $true)][string]$Root,
    [Parameter(Mandatory = $true)]$State
  )
  $allowedKeys = @("CAMPUS_SMOKE_DB_URL", "CAMPUS_SMOKE_DB_USER", "CAMPUS_SMOKE_DB_PASSWORD")
  $config = Read-CampusEnvValues -Root $Root -AllowedKeys $allowedKeys -RequiredKeys $allowedKeys
  $target = Resolve-SafeTestJdbcUrl -JdbcUrl $config["CAMPUS_SMOKE_DB_URL"]
  if ([string]$State.targetDatabase.host -cne $target.Host -or
      [int]$State.targetDatabase.port -ne $target.Port -or
      [string]$State.targetDatabase.databaseName -cne $target.DatabaseName) {
    throw "Target database does not match the active verification run state."
  }
  $psql = Resolve-CampusPsqlPath
  $psqlEnv = New-IsolatedProcessEnvironment -Role Psql -ExecutablePath $psql `
    -DatabasePassword $config["CAMPUS_SMOKE_DB_PASSWORD"]
  $idQuery = "SELECT current_database(), COALESCE(host(inet_server_addr()), ''), COALESCE(inet_server_port()::text, '')"
  $idArgs = @(
    "-X", "-w",
    "-h", $target.Host,
    "-p", [string]$target.Port,
    "-U", (ConvertTo-WindowsCommandLineArgument $config["CAMPUS_SMOKE_DB_USER"]),
    "-d", $target.DatabaseName,
    "-At",
    "-F", (ConvertTo-WindowsCommandLineArgument "|"),
    "-c", (ConvertTo-WindowsCommandLineArgument $idQuery)
  ) -join " "
  $idRes = Invoke-IsolatedProcess -FileName $psql -Arguments $idArgs -WorkingDirectory $Root -Environment $psqlEnv -TimeoutSeconds 10
  Test-DatabaseIdentity -ProcessResult $idRes -ExpectedHost $target.Host -ExpectedPort $target.Port -ExpectedDatabase $target.DatabaseName | Out-Null
  return [pscustomobject]@{
    Config = $config
    Target = $target
    Psql = $psql
    PsqlEnv = $psqlEnv
  }
}

function Wait-CampusPortsFreed {
  param([int[]]$Ports)
  for ($attempt = 0; $attempt -lt 25; $attempt++) {
    try {
      Assert-BackendPortsBindable -Ports $Ports
      return $true
    } catch {
      Start-Sleep -Milliseconds 150
    }
  }
  return $false
}

function Stop-SingleOwnedRecord {
  param(
    [Parameter(Mandatory = $true)]$State,
    [Parameter(Mandatory = $true)]$Record,
    [Parameter(Mandatory = $true)][string]$RunId
  )
  $singleState = New-CampusRunState -Root ([string]$State.repoRoot) -TargetDatabase $State.targetDatabase -RunId $RunId
  $singleState.createdAtUtc = $State.createdAtUtc
  $singleState.processes = @($Record)
  $stopResult = Stop-CampusOwnedProcessTree -State $singleState
  if (-not $stopResult.Succeeded) {
    throw "Could not verify ownership or terminate owned process $($Record.name) (PID $($Record.pid)). State was preserved."
  }
  $State.processes = @($State.processes | Where-Object {
    -not ([int]$_.pid -eq [int]$Record.pid -and [string]$_.startTimeUtc -ceq [string]$Record.startTimeUtc)
  })
}

function Start-OwnedRepairService {
  param(
    [Parameter(Mandatory = $true)][string]$Root,
    [Parameter(Mandatory = $true)][string]$StatePath,
    [Parameter(Mandatory = $true)]$State,
    [Parameter(Mandatory = $true)][string]$RunId,
    [Parameter(Mandatory = $true)]$DbInfo,
    [Parameter(Mandatory = $true)][string]$SeatUrl,
    [Parameter(Mandatory = $true)][string]$ApprovalUrl,
    [Parameter(Mandatory = $true)][string]$LogSuffix
  )
  $javaRuntime = Resolve-JavaExecutable
  $repairJar = Join-Path $Root "backend/repair-service/target/repair-service-0.1.0-SNAPSHOT-exec.jar"
  if (-not (Test-Path -LiteralPath $repairJar -PathType Leaf)) {
    throw "Missing repair jar."
  }
  $internalToken = Read-CampusMeshToken -StatePath $StatePath -RunId $RunId
  $runDir = Split-Path -Parent $StatePath
  $databaseUrl = "jdbc:postgresql://$($DbInfo.Target.Host):$($DbInfo.Target.Port)/$($DbInfo.Target.DatabaseName)"
  $environment = New-IsolatedProcessEnvironment -Role Repair `
    -ExecutablePath $javaRuntime.ExecutablePath `
    -DatabaseUrl $databaseUrl `
    -DatabaseUser $DbInfo.Config["CAMPUS_SMOKE_DB_USER"] `
    -DatabasePassword $DbInfo.Config["CAMPUS_SMOKE_DB_PASSWORD"] `
    -DemoInstant "2026-12-07T01:00:00Z" `
    -InternalToken $internalToken `
    -ServerPort 8094 `
    -SeatUrl $SeatUrl `
    -ApprovalUrl $ApprovalUrl
  $arguments = "-Dcampus.verify.runId=$RunId -jar " + (ConvertTo-WindowsCommandLineArgument $repairJar)
  $outLog = Join-Path $runDir "repair-$LogSuffix.out.log"
  $errLog = Join-Path $runDir "repair-$LogSuffix.err.log"

  $identity = Start-IsolatedDetachedProcess -FileName $javaRuntime.ExecutablePath `
    -Arguments $arguments -WorkingDirectory $Root -Environment $environment `
    -OutputPath $outLog -ErrorPath $errLog -RunId $RunId -RepoRoot $Root
  $record = $null
  try {
    if (-not (Test-ProcessIdentity -Identity $identity)) {
      throw "Restarted repair process identity could not be verified after launch."
    }
    $record = New-CampusRunProcessRecord -Identity $identity -Name "repair" -Role "repair" `
      -Port 8094 -CommandLineMarker "java-jar=repair runId=$RunId"
    $State.processes = @($State.processes) + $record
    Save-CampusRunState -StatePath $StatePath -State $State -ExpectedRepoRoot $Root
    Remove-CampusHandoffIdentityFile -Identity $identity

    if (-not (Wait-SpringHealth "http://127.0.0.1:8094/actuator/health/readiness" 90)) {
      throw "Restarted repair service did not become ready."
    }
    return $record
  } catch {
    $startErr = $_
    $rbRec = if ($record) { $record } else {
      New-CampusRunProcessRecord -Identity $identity -Name "repair" -Role "repair" `
        -Port 8094 -CommandLineMarker "java-jar=repair runId=$RunId"
    }
    try {
      Stop-SingleOwnedRecord -State $State -Record $rbRec -RunId $RunId
      Remove-CampusHandoffIdentityFile -Identity $identity
      Save-CampusRunState -StatePath $StatePath -State $State -ExpectedRepoRoot $Root
    } catch { }
    throw $startErr
  }
}

function Invoke-CampusFaultProxyControl {
  param(
    [Parameter(Mandatory = $true)][ValidateSet("Enable", "Disable", "Inspect")][string]$Action,
    [Parameter(Mandatory = $true)][string]$Root,
    [Parameter(Mandatory = $true)][string]$StatePath,
    [Parameter(Mandatory = $true)][string]$ExpectedRunId,
    [string]$TicketId,
    [switch]$AllowFaultInjection,
    [switch]$AllowDatabaseWrites
  )

  if ($Action -cne "Inspect" -and -not $AllowFaultInjection) {
    throw "Fault proxy requires explicit -AllowFaultInjection authorization."
  }
  $parsedRunId = [guid]::Empty
  if (-not [guid]::TryParse($ExpectedRunId, [ref]$parsedRunId)) {
    throw "Invalid verification run identifier."
  }
  $normalizedRunId = $parsedRunId.ToString("N")
  $normalizedRoot = (Resolve-Path -LiteralPath $Root).Path
  $fullStatePath = [IO.Path]::GetFullPath($StatePath)

  $runLock = $null
  try {
    $runLock = Enter-CampusRunLock -Root $normalizedRoot
    $state = Read-CampusRunState -StatePath $fullStatePath -ExpectedRepoRoot $normalizedRoot
    if (-not $state) { throw "Verification state is missing." }
    if ([string]$state.runId -cne $normalizedRunId) { throw "Verification state belongs to another run." }

    if ($Action -ceq "Inspect") {
      $parsedTicket = [guid]::Empty
      if ([string]::IsNullOrWhiteSpace($TicketId) -or -not [guid]::TryParse($TicketId, [ref]$parsedTicket)) {
        throw "Inspect requires a valid UUID TicketId."
      }
      $ticketGuid = $parsedTicket.ToString("D")
      $dbInfo = Assert-CampusSmokeDbIdentity -Root $normalizedRoot -State $state
      $fixture = Read-CampusFixtureManifest `
        -Path (Get-CampusFixtureManifestPath -StatePath $fullStatePath) `
        -ExpectedRunId $normalizedRunId -ExpectedRepoRoot $normalizedRoot `
        -AllowedLifecycles @("READY")
      $fixtureUsers = @($fixture.accounts | ForEach-Object { ConvertTo-CampusProxySqlLiteral ([string]$_.username) })
      $fixtureUserList = "(" + ($fixtureUsers -join ",") + ")"
      $fixtureRoom = ConvertTo-CampusProxySqlLiteral ([string]$fixture.room.id)

      $inspectSql = @"
WITH owned_ticket AS (
  SELECT * FROM repair_order
  WHERE id='$ticketGuid'::uuid
    AND room_id=$fixtureRoom
    AND (reporter IN $fixtureUserList OR technician IN $fixtureUserList)
)
SELECT json_build_object(
  'owned', EXISTS(SELECT 1 FROM owned_ticket),
  'orderStatus', (SELECT status FROM owned_ticket),
  'reference', (SELECT reference FROM owned_ticket),
  'stepCount', (SELECT count(*) FROM repair_step WHERE order_id IN (SELECT id FROM owned_ticket)),
  'stepActions', COALESCE((SELECT json_agg(action ORDER BY seq) FROM repair_step WHERE order_id IN (SELECT id FROM owned_ticket)), '[]'::json),
  'commands', COALESCE((
    SELECT json_agg(json_build_object(
      'operation', operation,
      'status', status,
      'attemptCount', attempt_count,
      'lastHttpStatus', last_http_status,
      'lastErrorCode', last_error_code,
      'everUncertain', ever_uncertain,
      'completed', completed_at IS NOT NULL,
      'hasReviewSince', review_since IS NOT NULL
    ) ORDER BY operation)
    FROM repair_command
    WHERE order_id IN (SELECT id FROM owned_ticket)
  ), '[]'::json),
  'repairBlockCount', (SELECT count(*) FROM seat_repair_block WHERE ticket_id IN (SELECT id FROM owned_ticket)),
  'repairBlockRoomId', (SELECT room_id FROM seat_repair_block WHERE ticket_id IN (SELECT id FROM owned_ticket) LIMIT 1),
  'repairBlockReleased', EXISTS(SELECT 1 FROM seat_repair_block WHERE ticket_id IN (SELECT id FROM owned_ticket) AND released_at IS NOT NULL),
  'fencingActive', EXISTS(SELECT 1 FROM seat_cancelled_source WHERE kind='REPAIR' AND source_id IN (SELECT id FROM owned_ticket)),
  'affectedApplicationIds', COALESCE((SELECT json_agg(application_id ORDER BY application_id) FROM seat_repair_affected_application WHERE ticket_id IN (SELECT id FROM owned_ticket)), '[]'::json),
  'cancelledReservationCount', (SELECT count(*) FROM seat_reservation WHERE repair_ticket IN (SELECT id FROM owned_ticket)),
  'notifyOutboxCount', (SELECT count(*) FROM notification_outbox WHERE business_key LIKE ('M3:' || (SELECT id::text FROM owned_ticket) || ':ROOM_APPLICATION:%')),
  'notifyOutboxDistinctPairs', (SELECT count(*) FROM (SELECT DISTINCT business_key, username FROM notification_outbox WHERE business_key LIKE ('M3:' || (SELECT id::text FROM owned_ticket) || ':ROOM_APPLICATION:%')) p),
  'commandReviewedAuditCount', (SELECT count(*) FROM audit_event WHERE resource_type='REPAIR' AND resource_id=(SELECT id::text FROM owned_ticket) AND action='COMMAND_REVIEWED')
)::text;
"@
      $inspectArgs = @("-X","-w","-q","-At","-h",$dbInfo.Target.Host,"-p",[string]$dbInfo.Target.Port,"-U",(ConvertTo-WindowsCommandLineArgument $dbInfo.Config["CAMPUS_SMOKE_DB_USER"]),"-d",$dbInfo.Target.DatabaseName,"-c",(ConvertTo-WindowsCommandLineArgument $inspectSql)) -join " "
      $inspectRes = Invoke-IsolatedProcess -FileName $dbInfo.Psql -Arguments $inspectArgs -WorkingDirectory $normalizedRoot -Environment $dbInfo.PsqlEnv -TimeoutSeconds 15
      if ($inspectRes.ExitCode -ne 0) { throw "Read-only WP-02c inspection query failed." }
      $snapshot = $inspectRes.StdOut.Trim() | ConvertFrom-Json
      if (-not [bool]$snapshot.owned) { throw "Ticket is not owned by the active verification run." }
      $snapshot.PSObject.Properties.Remove("owned")
      return $snapshot
    }

    Assert-DatabaseWriteAuthorization -AllowDatabaseWrites:$AllowDatabaseWrites
    $dbInfo = Assert-CampusSmokeDbIdentity -Root $normalizedRoot -State $state
    $repairRecords = @($state.processes | Where-Object {
      [string]$_.name -ceq "repair" -and [string]$_.role -ceq "repair" -and [int]$_.port -eq 8094
    })
    $proxyRecords = @($state.processes | Where-Object {
      [string]$_.name -ceq "fault-proxy" -and [string]$_.role -ceq "fault-proxy" -and [int]$_.port -eq 18194
    })

    if ($Action -ceq "Enable") {
      if ($proxyRecords.Count -ne 0) {
        throw "A fault-proxy process is already registered in verification state."
      }
      if ($repairRecords.Count -ne 1) {
        throw "Expected exactly one owned repair service record in verification state."
      }
      Assert-BackendPortsBindable -Ports @(18192, 18193, 18194)

      $fixture = Read-CampusFixtureManifest `
        -Path (Get-CampusFixtureManifestPath -StatePath $fullStatePath) `
        -ExpectedRunId $normalizedRunId -ExpectedRepoRoot $normalizedRoot `
        -AllowedLifecycles @("READY")
      $fixtureUsers = @($fixture.accounts | ForEach-Object { ConvertTo-CampusProxySqlLiteral ([string]$_.username) })
      $fixtureUserList = "(" + ($fixtureUsers -join ",") + ")"
      $fixtureRoom = ConvertTo-CampusProxySqlLiteral ([string]$fixture.room.id)
      $cleanSql = @"
SELECT
  (SELECT count(*) FROM repair_order
   WHERE room_id=$fixtureRoom OR reporter IN $fixtureUserList OR technician IN $fixtureUserList)
  + (SELECT count(*) FROM seat_room_hold WHERE room_id=$fixtureRoom)
  + (SELECT count(*) FROM room_application WHERE room_id=$fixtureRoom)
  + (SELECT count(*) FROM seat_reservation
     WHERE seat_id IN (SELECT id FROM seat_catalog WHERE room_id=$fixtureRoom))
  + (SELECT count(*) FROM notification_outbox WHERE username IN $fixtureUserList);
"@
      $cleanArgs = @("-X","-w","-q","-At","-h",$dbInfo.Target.Host,"-p",[string]$dbInfo.Target.Port,
        "-U",(ConvertTo-WindowsCommandLineArgument $dbInfo.Config["CAMPUS_SMOKE_DB_USER"]),
        "-d",$dbInfo.Target.DatabaseName,
        "-c",(ConvertTo-WindowsCommandLineArgument $cleanSql)) -join " "
      $cleanRes = Invoke-IsolatedProcess -FileName $dbInfo.Psql -Arguments $cleanArgs `
        -WorkingDirectory $normalizedRoot -Environment $dbInfo.PsqlEnv -TimeoutSeconds 15
      if ($cleanRes.ExitCode -ne 0) {
        throw "Could not verify fresh WP-02c fixture isolation."
      }
      $businessRows = 0
      if (-not [int]::TryParse($cleanRes.StdOut.Trim(), [ref]$businessRows) -or $businessRows -ne 0) {
        throw "WP-02c requires a clean fixture run; existing business data belongs to another test suite."
      }

      $node = (Get-Command node.exe -CommandType Application -ErrorAction Stop).Source
      $proxyScript = Join-Path $PSScriptRoot "fault-proxy.js"
      if (-not (Test-Path -LiteralPath $proxyScript -PathType Leaf)) {
        throw "Missing fault-proxy.js."
      }
      $controlToken = [guid]::NewGuid().ToString("N") + [guid]::NewGuid().ToString("N")
      $proxyEnv = New-CampusSystemEnvironment -ExecutablePath $node
      $proxyEnv["FAULT_PROXY_SEAT_PORT"] = "18192"
      $proxyEnv["FAULT_PROXY_APPROVAL_PORT"] = "18193"
      $proxyEnv["FAULT_PROXY_CONTROL_PORT"] = "18194"
      $proxyEnv["FAULT_PROXY_SEAT_TARGET"] = "http://127.0.0.1:8092"
      $proxyEnv["FAULT_PROXY_APPROVAL_TARGET"] = "http://127.0.0.1:8093"
      $proxyEnv["FAULT_PROXY_CONTROL_TOKEN"] = $controlToken

      $runDir = Split-Path -Parent $fullStatePath
      $proxyIdentity = Start-IsolatedDetachedProcess -FileName $node `
        -Arguments (ConvertTo-WindowsCommandLineArgument $proxyScript) `
        -WorkingDirectory $normalizedRoot -Environment $proxyEnv `
        -OutputPath (Join-Path $runDir "fault-proxy.out.log") `
        -ErrorPath (Join-Path $runDir "fault-proxy.err.log") `
        -RunId $normalizedRunId -RepoRoot $normalizedRoot
      $proxyRecord = $null
      try {
        if (-not (Test-ProcessIdentity -Identity $proxyIdentity)) {
          throw "Fault proxy process identity could not be verified after launch."
        }
        $proxyRecord = New-CampusRunProcessRecord -Identity $proxyIdentity -Name "fault-proxy" -Role "fault-proxy" `
          -Port 18194 -CommandLineMarker "fault-proxy.js runId=$normalizedRunId"
        $state.processes = @($state.processes) + $proxyRecord
        Save-CampusRunState -StatePath $fullStatePath -State $state -ExpectedRepoRoot $normalizedRoot
        Remove-CampusHandoffIdentityFile -Identity $proxyIdentity

        if (-not (Wait-SpringHealth "http://127.0.0.1:18194/health" 20)) {
          throw "Fault proxy control server did not become ready."
        }
      } catch {
        $err = $_
        $rbRec = if ($proxyRecord) { $proxyRecord } else {
          New-CampusRunProcessRecord -Identity $proxyIdentity -Name "fault-proxy" -Role "fault-proxy" `
            -Port 18194 -CommandLineMarker "fault-proxy.js runId=$normalizedRunId"
        }
        try {
          Stop-SingleOwnedRecord -State $state -Record $rbRec -RunId $normalizedRunId
          Remove-CampusHandoffIdentityFile -Identity $proxyIdentity
          Save-CampusRunState -StatePath $fullStatePath -State $state -ExpectedRepoRoot $normalizedRoot
        } catch { }
        throw $err
      }

      $oldRepair = $repairRecords[0]
      Stop-SingleOwnedRecord -State $state -Record $oldRepair -RunId $normalizedRunId
      Save-CampusRunState -StatePath $fullStatePath -State $state -ExpectedRepoRoot $normalizedRoot
      if (-not (Wait-CampusPortsFreed -Ports @(8094))) {
        throw "Owned repair process stopped, but port 8094 is still occupied."
      }

      $newRepair = Start-OwnedRepairService -Root $normalizedRoot -StatePath $fullStatePath -State $state `
        -RunId $normalizedRunId -DbInfo $dbInfo `
        -SeatUrl "http://127.0.0.1:18192" -ApprovalUrl "http://127.0.0.1:18193" -LogSuffix "proxied"

      return [ordered]@{
        action = "Enable"
        runId = $normalizedRunId
        proxyPid = [int]$proxyRecord.pid
        controlUrl = "http://127.0.0.1:18194"
        controlToken = $controlToken
        stoppedRepairPid = [int]$oldRepair.pid
        restartedRepairPid = [int]$newRepair.pid
        seatProxyPort = 18192
        approvalProxyPort = 18193
        ready = $true
      }
    }

    # Action -ceq "Disable"
    $stoppedRepairPid = $null
    if ($repairRecords.Count -eq 1) {
      $stoppedRepairPid = [int]$repairRecords[0].pid
      Stop-SingleOwnedRecord -State $state -Record $repairRecords[0] -RunId $normalizedRunId
      Save-CampusRunState -StatePath $fullStatePath -State $state -ExpectedRepoRoot $normalizedRoot
      if (-not (Wait-CampusPortsFreed -Ports @(8094))) {
        throw "Owned repair process stopped, but port 8094 is still occupied."
      }
    }
    $stoppedProxyPid = $null
    if ($proxyRecords.Count -eq 1) {
      $stoppedProxyPid = [int]$proxyRecords[0].pid
      Stop-SingleOwnedRecord -State $state -Record $proxyRecords[0] -RunId $normalizedRunId
      Save-CampusRunState -StatePath $fullStatePath -State $state -ExpectedRepoRoot $normalizedRoot
      if (-not (Wait-CampusPortsFreed -Ports @(18192, 18193, 18194))) {
        throw "Owned fault-proxy stopped, but proxy ports are still occupied."
      }
    }

    $restoredRepair = Start-OwnedRepairService -Root $normalizedRoot -StatePath $fullStatePath -State $state `
      -RunId $normalizedRunId -DbInfo $dbInfo `
      -SeatUrl "http://127.0.0.1:8092" -ApprovalUrl "http://127.0.0.1:8093" -LogSuffix "restored"

    return [ordered]@{
      action = "Disable"
      runId = $normalizedRunId
      stoppedProxyPid = $stoppedProxyPid
      stoppedRepairPid = $stoppedRepairPid
      restoredRepairPid = [int]$restoredRepair.pid
      ready = $true
    }
  } finally {
    if ($runLock) {
      Exit-CampusRunLock -Lock $runLock
    }
  }
}

if ($MyInvocation.InvocationName -ne ".") {
  $exitCode = 0
  try {
    $resolvedRoot = if ($Root) { (Resolve-Path -LiteralPath $Root).Path } else { Find-CampusRoot }
    $result = Invoke-CampusFaultProxyControl -Action $Action -Root $resolvedRoot `
      -StatePath $StatePath -ExpectedRunId $ExpectedRunId -TicketId $TicketId `
      -AllowFaultInjection:$AllowFaultInjection -AllowDatabaseWrites:$AllowDatabaseWrites
    $json = $result | ConvertTo-Json -Depth 6
    if (-not [string]::IsNullOrWhiteSpace($OutputJsonPath)) {
      $fullOut = [IO.Path]::GetFullPath($OutputJsonPath)
      $tmpOut = $fullOut + "." + [guid]::NewGuid().ToString("N") + ".tmp"
      [IO.File]::WriteAllText($tmpOut, $json + "`n", [Text.UTF8Encoding]::new($false))
      if (Test-Path -LiteralPath $fullOut -PathType Leaf) {
        [IO.File]::Replace($tmpOut, $fullOut, $null)
      } else {
        [IO.File]::Move($tmpOut, $fullOut)
      }
    } else {
      Write-Output $json
    }
  } catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    $exitCode = 1
  }
  exit $exitCode
}
