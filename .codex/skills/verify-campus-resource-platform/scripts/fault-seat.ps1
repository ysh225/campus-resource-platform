[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)]
  [ValidateSet("Stop", "Start", "Inspect")]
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

function ConvertTo-CampusFaultSqlLiteral {
  param([string]$Value)
  return "'" + $Value.Replace("'", "''") + "'"
}

function Invoke-CampusOwnedSeatFault {
  param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("Stop", "Start", "Inspect")]
    [string]$Action,
    [Parameter(Mandatory = $true)]
    [string]$Root,
    [Parameter(Mandatory = $true)]
    [string]$StatePath,
    [Parameter(Mandatory = $true)]
    [string]$ExpectedRunId,
    [string]$TicketId,
    [switch]$AllowFaultInjection,
    [switch]$AllowDatabaseWrites
  )

  if ($Action -cne "Inspect" -and -not $AllowFaultInjection) {
    throw "Fault injection requires explicit -AllowFaultInjection authorization."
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
    if (-not $state) {
      throw "Verification state is missing."
    }
    if ([string]$state.runId -cne $normalizedRunId) {
      throw "Verification state belongs to another run."
    }

    $seatRecords = @($state.processes | Where-Object {
      [string]$_.name -ceq "seat" -and [string]$_.role -ceq "seat" -and [int]$_.port -eq 8092
    })

    if ($Action -ceq "Inspect") {
      $parsedTicket = [guid]::Empty
      if ([string]::IsNullOrWhiteSpace($TicketId) -or -not [guid]::TryParse($TicketId, [ref]$parsedTicket)) {
        throw "Inspect requires a valid UUID TicketId."
      }
      $ticketGuid = $parsedTicket.ToString("D")
      $allowedKeys = @("CAMPUS_SMOKE_DB_URL", "CAMPUS_SMOKE_DB_USER", "CAMPUS_SMOKE_DB_PASSWORD")
      $config = Read-CampusEnvValues -Root $normalizedRoot -AllowedKeys $allowedKeys -RequiredKeys $allowedKeys
      $target = Resolve-SafeTestJdbcUrl -JdbcUrl $config["CAMPUS_SMOKE_DB_URL"]
      $psql = if ($env:CAMPUS_PSQL -and (Test-Path -LiteralPath $env:CAMPUS_PSQL -PathType Leaf)) {
        (Resolve-Path -LiteralPath $env:CAMPUS_PSQL).Path
      } else {
        $cmd = Get-Command psql.exe -CommandType Application -ErrorAction SilentlyContinue
        if ($cmd) { $cmd.Source } else { throw "psql.exe is required for read-only inspection." }
      }
      $psqlEnv = New-IsolatedProcessEnvironment -Role Psql -ExecutablePath $psql `
        -DatabasePassword $config["CAMPUS_SMOKE_DB_PASSWORD"]
      $idQuery = "SELECT current_database(), COALESCE(host(inet_server_addr()), ''), COALESCE(inet_server_port()::text, '')"
      $idArgs = @("-X","-w","-h",$target.Host,"-p",[string]$target.Port,"-U",(ConvertTo-WindowsCommandLineArgument $config["CAMPUS_SMOKE_DB_USER"]),"-d",$target.DatabaseName,"-At","-F",(ConvertTo-WindowsCommandLineArgument "|"),"-c",(ConvertTo-WindowsCommandLineArgument $idQuery)) -join " "
      $idRes = Invoke-IsolatedProcess -FileName $psql -Arguments $idArgs -WorkingDirectory $normalizedRoot -Environment $psqlEnv -TimeoutSeconds 10
      Test-DatabaseIdentity -ProcessResult $idRes -ExpectedHost $target.Host -ExpectedPort $target.Port -ExpectedDatabase $target.DatabaseName | Out-Null
      $fixture = Read-CampusFixtureManifest `
        -Path (Get-CampusFixtureManifestPath -StatePath $fullStatePath) `
        -ExpectedRunId $normalizedRunId -ExpectedRepoRoot $normalizedRoot `
        -AllowedLifecycles @("READY")
      $fixtureUsers = @($fixture.accounts | ForEach-Object {
        ConvertTo-CampusFaultSqlLiteral ([string]$_.username)
      })
      $fixtureUserList = "(" + ($fixtureUsers -join ",") + ")"
      $fixtureRoom = ConvertTo-CampusFaultSqlLiteral ([string]$fixture.room.id)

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
  'commandCount', (SELECT count(*) FROM repair_command WHERE order_id IN (SELECT id FROM owned_ticket)),
  'pendingCommandCount', (SELECT count(*) FROM repair_command WHERE order_id IN (SELECT id FROM owned_ticket) AND completed_at IS NULL),
  'startCommandExists', EXISTS(SELECT 1 FROM repair_command WHERE order_id IN (SELECT id FROM owned_ticket) AND operation='START'),
  'startCommandCompleted', EXISTS(SELECT 1 FROM repair_command WHERE order_id IN (SELECT id FROM owned_ticket) AND operation='START' AND completed_at IS NOT NULL),
  'repairBlockCount', (SELECT count(*) FROM seat_repair_block WHERE ticket_id IN (SELECT id FROM owned_ticket)),
  'repairBlockReleased', EXISTS(SELECT 1 FROM seat_repair_block WHERE ticket_id IN (SELECT id FROM owned_ticket) AND released_at IS NOT NULL),
  'cancelledReservationCount', (SELECT count(*) FROM seat_reservation WHERE repair_ticket IN (SELECT id FROM owned_ticket))
)::text;
"@
      $inspectArgs = @("-X","-w","-q","-At","-h",$target.Host,"-p",[string]$target.Port,"-U",(ConvertTo-WindowsCommandLineArgument $config["CAMPUS_SMOKE_DB_USER"]),"-d",$target.DatabaseName,"-c",(ConvertTo-WindowsCommandLineArgument $inspectSql)) -join " "
      $inspectRes = Invoke-IsolatedProcess -FileName $psql -Arguments $inspectArgs -WorkingDirectory $normalizedRoot -Environment $psqlEnv -TimeoutSeconds 15
      if ($inspectRes.ExitCode -ne 0) {
        throw "Read-only fault inspection query failed."
      }
      $snapshot = $inspectRes.StdOut.Trim() | ConvertFrom-Json
      if (-not [bool]$snapshot.owned) {
        throw "Ticket is not owned by the active verification run."
      }
      $snapshot.PSObject.Properties.Remove("owned")
      return $snapshot
    }

    if ($Action -ceq "Stop") {
      if ($seatRecords.Count -ne 1) {
        throw "Expected exactly one owned seat service record in verification state."
      }
      $seatRecord = $seatRecords[0]
      $seatOnlyState = New-CampusRunState -Root ([string]$state.repoRoot) `
        -TargetDatabase $state.targetDatabase -RunId $normalizedRunId
      $seatOnlyState.createdAtUtc = $state.createdAtUtc
      $seatOnlyState.processes = @($seatRecord)

      $stopResult = Stop-CampusOwnedProcessTree -State $seatOnlyState
      if (-not $stopResult.Succeeded) {
        throw "Could not verify ownership or terminate the owned seat service. State was preserved."
      }

      $remainingProcesses = @($state.processes | Where-Object {
        -not ([string]$_.name -ceq "seat" -and [string]$_.role -ceq "seat" -and
          [int]$_.pid -eq [int]$seatRecord.pid -and
          [string]$_.startTimeUtc -ceq [string]$seatRecord.startTimeUtc)
      })
      $state.processes = $remainingProcesses
      Save-CampusRunState -StatePath $fullStatePath -State $state -ExpectedRepoRoot $normalizedRoot

      $portFreed = $false
      for ($attempt = 0; $attempt -lt 20; $attempt++) {
        try {
          Assert-BackendPortsBindable -Ports @(8092)
          $portFreed = $true
          break
        } catch {
          Start-Sleep -Milliseconds 150
        }
      }
      if (-not $portFreed) {
        throw "Owned seat process stopped, but port 8092 is still occupied."
      }

      return [ordered]@{
        action = "Stop"
        service = "seat"
        runId = $normalizedRunId
        stoppedPid = [int]$seatRecord.pid
        port = 8092
        remainingProcessCount = $remainingProcesses.Count
      }
    }

    # Action -ceq "Start"
    Assert-DatabaseWriteAuthorization -AllowDatabaseWrites:$AllowDatabaseWrites
    if ($seatRecords.Count -ne 0) {
      throw "An owned seat service record is already registered in verification state."
    }
    Assert-BackendPortsBindable -Ports @(8092)

    $allowedKeys = @(
      "CAMPUS_SMOKE_DB_URL",
      "CAMPUS_SMOKE_DB_USER",
      "CAMPUS_SMOKE_DB_PASSWORD"
    )
    $config = Read-CampusEnvValues -Root $normalizedRoot -AllowedKeys $allowedKeys -RequiredKeys $allowedKeys
    $target = Resolve-SafeTestJdbcUrl -JdbcUrl $config["CAMPUS_SMOKE_DB_URL"]
    if ([string]$state.targetDatabase.host -cne $target.Host -or
        [int]$state.targetDatabase.port -ne $target.Port -or
        [string]$state.targetDatabase.databaseName -cne $target.DatabaseName) {
      throw "Target database does not match the active verification run state."
    }

    $javaRuntime = Resolve-JavaExecutable
    $psql = if ($env:CAMPUS_PSQL) {
      if (Test-Path -LiteralPath $env:CAMPUS_PSQL -PathType Leaf) {
        (Resolve-Path -LiteralPath $env:CAMPUS_PSQL).Path
      } else {
        throw "The configured psql executable is invalid."
      }
    } else {
      $cmd = Get-Command psql.exe -CommandType Application -ErrorAction SilentlyContinue
      if ($cmd) { $cmd.Source } else { throw "psql.exe is required for database identity verification." }
    }

    $query = "SELECT current_database(), COALESCE(host(inet_server_addr()), ''), COALESCE(inet_server_port()::text, '')"
    $psqlArguments = @(
      "-X", "-w",
      "-h", $target.Host,
      "-p", [string]$target.Port,
      "-U", (ConvertTo-WindowsCommandLineArgument $config["CAMPUS_SMOKE_DB_USER"]),
      "-d", $target.DatabaseName,
      "-At",
      "-F", (ConvertTo-WindowsCommandLineArgument "|"),
      "-c", (ConvertTo-WindowsCommandLineArgument $query)
    ) -join " "
    $psqlEnvironment = New-IsolatedProcessEnvironment -Role Psql -ExecutablePath $psql `
      -DatabasePassword $config["CAMPUS_SMOKE_DB_PASSWORD"]
    $psqlResult = Invoke-IsolatedProcess -FileName $psql -Arguments $psqlArguments `
      -WorkingDirectory $normalizedRoot -Environment $psqlEnvironment -TimeoutSeconds 10
    Test-DatabaseIdentity -ProcessResult $psqlResult -ExpectedHost $target.Host `
      -ExpectedPort $target.Port -ExpectedDatabase $target.DatabaseName | Out-Null

    $seatJar = Join-Path $normalizedRoot "backend/seat-service/target/seat-service-0.1.0-SNAPSHOT-exec.jar"
    if (-not (Test-Path -LiteralPath $seatJar -PathType Leaf)) {
      throw "Missing seat jar."
    }
    $internalToken = Read-CampusMeshToken -StatePath $fullStatePath -RunId $normalizedRunId
    $runDir = Split-Path -Parent $fullStatePath
    $databaseUrl = "jdbc:postgresql://$($target.Host):$($target.Port)/$($target.DatabaseName)"
    $demoInstant = "2026-12-07T01:00:00Z"

    $environment = New-IsolatedProcessEnvironment -Role Seat `
      -ExecutablePath $javaRuntime.ExecutablePath `
      -DatabaseUrl $databaseUrl `
      -DatabaseUser $config["CAMPUS_SMOKE_DB_USER"] `
      -DatabasePassword $config["CAMPUS_SMOKE_DB_PASSWORD"] `
      -DemoInstant $demoInstant `
      -InternalToken $internalToken `
      -ServerPort 8092
    $arguments = "-Dcampus.verify.runId=$normalizedRunId -jar " + (ConvertTo-WindowsCommandLineArgument $seatJar)
    $outLog = Join-Path $runDir "seat-recovery.out.log"
    $errLog = Join-Path $runDir "seat-recovery.err.log"

    $seatIdentity = Start-IsolatedDetachedProcess -FileName $javaRuntime.ExecutablePath `
      -Arguments $arguments -WorkingDirectory $normalizedRoot -Environment $environment `
      -OutputPath $outLog -ErrorPath $errLog -RunId $normalizedRunId -RepoRoot $normalizedRoot
    $seatRecord = $null
    try {
      if (-not (Test-ProcessIdentity -Identity $seatIdentity)) {
        throw "Restarted seat process identity could not be verified after launch."
      }
      $seatRecord = New-CampusRunProcessRecord -Identity $seatIdentity -Name "seat" -Role "seat" `
        -Port 8092 -CommandLineMarker "java-jar=seat runId=$normalizedRunId"
      $state.processes = @($state.processes) + $seatRecord
      Save-CampusRunState -StatePath $fullStatePath -State $state -ExpectedRepoRoot $normalizedRoot
      Remove-CampusHandoffIdentityFile -Identity $seatIdentity

      if (-not (Wait-SpringHealth "http://127.0.0.1:8092/actuator/health/readiness" 90)) {
        throw "Restarted seat service did not become ready."
      }
      return [ordered]@{
        action = "Start"
        service = "seat"
        runId = $normalizedRunId
        startedPid = [int]$seatRecord.pid
        port = 8092
        ready = $true
        processCount = @($state.processes).Count
      }
    } catch {
      $startError = $_
      $rollbackRecord = if ($seatRecord) {
        $seatRecord
      } else {
        New-CampusRunProcessRecord -Identity $seatIdentity -Name "seat" -Role "seat" `
          -Port 8092 -CommandLineMarker "java-jar=seat runId=$normalizedRunId"
      }
      $rollbackOnly = New-CampusRunState -Root ([string]$state.repoRoot) `
        -TargetDatabase $state.targetDatabase -RunId $normalizedRunId
      $rollbackOnly.createdAtUtc = $state.createdAtUtc
      $rollbackOnly.processes = @($rollbackRecord)
      $rb = Stop-CampusOwnedProcessTree -State $rollbackOnly
      if ($rb.Succeeded) {
        Remove-CampusHandoffIdentityFile -Identity $seatIdentity
        $state.processes = @($state.processes | Where-Object {
          -not ([int]$_.pid -eq [int]$rollbackRecord.pid -and
            [string]$_.startTimeUtc -ceq [string]$rollbackRecord.startTimeUtc)
        })
        Save-CampusRunState -StatePath $fullStatePath -State $state -ExpectedRepoRoot $normalizedRoot
      }
      throw $startError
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
    $result = Invoke-CampusOwnedSeatFault -Action $Action -Root $resolvedRoot `
      -StatePath $StatePath -ExpectedRunId $ExpectedRunId -TicketId $TicketId `
      -AllowFaultInjection:$AllowFaultInjection -AllowDatabaseWrites:$AllowDatabaseWrites
    $json = $result | ConvertTo-Json -Depth 4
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
