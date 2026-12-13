$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "common.ps1")
. (Join-Path $PSScriptRoot "fixture-state.ps1")

function ConvertTo-CampusFixtureSqlLiteral {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Value
  )
  if ($Value.IndexOf([char]0) -ge 0) {
    throw "Invalid fixture SQL value."
  }
  return "'" + $Value.Replace("'", "''") + "'"
}

function Get-CampusFixtureContext {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Root,
    [Parameter(Mandatory = $true)]
    [string]$StatePath
  )

  $state = Read-CampusRunState -StatePath $StatePath -ExpectedRepoRoot $Root
  if ($null -eq $state) {
    throw "A verification run state is required before fixture operations."
  }
  $allowed = @(
    "CAMPUS_SMOKE_DB_URL",
    "CAMPUS_SMOKE_DB_USER",
    "CAMPUS_SMOKE_DB_PASSWORD",
    "CAMPUS_DEMO_PASSWORD"
  )
  $config = Read-CampusEnvValues -Root $Root -AllowedKeys $allowed -RequiredKeys $allowed
  $environmentTarget = Resolve-SafeTestJdbcUrl -JdbcUrl $config["CAMPUS_SMOKE_DB_URL"]
  if ([string]$state.targetDatabase.host -cne $environmentTarget.Host -or
      [int]$state.targetDatabase.port -ne $environmentTarget.Port -or
      [string]$state.targetDatabase.databaseName -cne $environmentTarget.DatabaseName) {
    throw "Fixture database configuration does not match the verification run."
  }
  return [pscustomobject]@{
    Root = Get-NormalizedCampusRoot -Root $Root
    StatePath = [IO.Path]::GetFullPath($StatePath)
    State = $state
    Config = $config
    Target = $environmentTarget
    Plan = New-CampusFixturePlan -RunId ([string]$state.runId) `
      -Root $Root -TargetDatabase $environmentTarget
    ManifestPath = Get-CampusFixtureManifestPath -StatePath $StatePath
  }
}

function Resolve-CampusFixturePsqlExecutable {
  if (-not [string]::IsNullOrWhiteSpace($env:CAMPUS_PSQL)) {
    if (Test-Path -LiteralPath $env:CAMPUS_PSQL -PathType Leaf) {
      return (Resolve-Path -LiteralPath $env:CAMPUS_PSQL).Path
    }
    throw "The configured psql executable is invalid."
  }
  $command = Get-Command psql.exe -CommandType Application -ErrorAction SilentlyContinue
  if (-not $command) {
    throw "psql.exe is required for fixture lifecycle operations."
  }
  return $command.Source
}

function Invoke-CampusFixturePsql {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Purpose,
    [Parameter(Mandatory = $true)]
    $Context,
    [Parameter(Mandatory = $true)]
    [string]$Sql,
    [int]$TimeoutSeconds = 30,
    [scriptblock]$ProcessExecutor
  )

  $psql = Resolve-CampusFixturePsqlExecutable
  $sqlTempDir = if ($Context.StatePath) {
    $parent = Split-Path -Parent ([IO.Path]::GetFullPath([string]$Context.StatePath))
    if (-not [string]::IsNullOrWhiteSpace($parent) -and (Test-Path -LiteralPath $parent -PathType Container)) { $parent } else { [IO.Path]::GetTempPath() }
  } else {
    [IO.Path]::GetTempPath()
  }
  $sqlFile = Join-Path $sqlTempDir ("campus-psql-" + [guid]::NewGuid().ToString("N") + ".sql")
  $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
  [IO.File]::WriteAllText($sqlFile, $Sql, $utf8NoBom)
  try {
    $psqlArguments = @(
      "-X",
      "-w",
      "-v", "ON_ERROR_STOP=1",
      "-h", $Context.Target.Host,
      "-p", [string]$Context.Target.Port,
      "-U", (ConvertTo-WindowsCommandLineArgument $Context.Config["CAMPUS_SMOKE_DB_USER"]),
      "-d", $Context.Target.DatabaseName,
      "-q",
      "-At",
      "-F", (ConvertTo-WindowsCommandLineArgument "|"),
      "-f", (ConvertTo-WindowsCommandLineArgument $sqlFile)
    ) -join " "
    $psqlEnvironment = New-IsolatedProcessEnvironment -Role Psql -ExecutablePath $psql `
      -DatabasePassword $Context.Config["CAMPUS_SMOKE_DB_PASSWORD"]
    $spec = [pscustomobject]@{
      Purpose = $Purpose
      FileName = $psql
      Arguments = $psqlArguments
      WorkingDirectory = $Context.Root
      Environment = $psqlEnvironment
      TimeoutSeconds = $TimeoutSeconds
      Sql = $Sql
      SqlFilePath = $sqlFile
    }
    if ($ProcessExecutor) {
      return & $ProcessExecutor $spec
    }
    return Invoke-IsolatedProcess -FileName $psql -Arguments $psqlArguments `
      -WorkingDirectory $Context.Root -Environment $psqlEnvironment `
      -TimeoutSeconds $TimeoutSeconds
  } finally {
    Remove-Item -LiteralPath $sqlFile -Force -ErrorAction SilentlyContinue
  }
}

function Assert-CampusFixtureDatabaseIdentity {
  param(
    [Parameter(Mandatory = $true)]
    $Context,
    [scriptblock]$ProcessExecutor
  )
  $query = "SELECT current_database(), COALESCE(host(inet_server_addr()), ''), COALESCE(inet_server_port()::text, '')"
  $result = Invoke-CampusFixturePsql -Purpose "Identity" -Context $Context `
    -Sql $query -TimeoutSeconds 30 -ProcessExecutor $ProcessExecutor
  return Test-DatabaseIdentity -ProcessResult $result `
    -ExpectedHost $Context.Target.Host -ExpectedPort $Context.Target.Port `
    -ExpectedDatabase $Context.Target.DatabaseName
}

function Get-CampusFixtureListSql {
  param(
    [Parameter(Mandatory = $true)]
    [string[]]$Values
  )
  return "(" + (($Values | ForEach-Object {
    ConvertTo-CampusFixtureSqlLiteral $_
  }) -join ",") + ")"
}

function Get-CampusFixturePrepareSql {
  param(
    [Parameter(Mandatory = $true)]
    $Plan,
    [string]$ExpectedUser = ""
  )
  $accountSql = New-Object Text.StringBuilder
  foreach ($account in @($Plan.accounts)) {
    $username = ConvertTo-CampusFixtureSqlLiteral ([string]$account.username)
    $display = ConvertTo-CampusFixtureSqlLiteral (
      "M3 fixture $($Plan.token) $($account.role)"
    )
    $role = ConvertTo-CampusFixtureSqlLiteral ([string]$account.accountRole)
    $seed = ConvertTo-CampusFixtureSqlLiteral ([string]$account.seed)
    [void]$accountSql.AppendLine(
      "INSERT INTO identity_account(username,display_name,department,role,password_hash) " +
      "SELECT $username,$display,'CS',$role,password_hash FROM identity_account WHERE username=$seed;"
    )
    if ([string]$account.accountRole -ceq "STAFF") {
      [void]$accountSql.AppendLine(
        "INSERT INTO access_grant(username,role_name,scope,scope_value) " +
        "SELECT $username,role_name,scope,scope_value FROM access_grant WHERE username=$seed;"
      )
    }
  }

  $usernames = Get-CampusFixtureListSql -Values @(
    $Plan.accounts | ForEach-Object { [string]$_.username }
  )
  $seatIds = Get-CampusFixtureListSql -Values @($Plan.room.seatIds)
  $roomId = ConvertTo-CampusFixtureSqlLiteral ([string]$Plan.room.id)
  $roomName = ConvertTo-CampusFixtureSqlLiteral ([string]$Plan.room.name)
  $department = ConvertTo-CampusFixtureSqlLiteral ([string]$Plan.room.department)
  $building = ConvertTo-CampusFixtureSqlLiteral ([string]$Plan.building)
  $roomNumber = ConvertTo-CampusFixtureSqlLiteral ([string]$Plan.room.roomNumber)
  $admin = ConvertTo-CampusFixtureSqlLiteral (
    [string](@($Plan.accounts | Where-Object { $_.role -ceq "admin" })[0].username)
  )
  $expectedUserGuard = ""
  if (-not [string]::IsNullOrWhiteSpace($ExpectedUser)) {
    $expectedUserSql = ConvertTo-CampusFixtureSqlLiteral $ExpectedUser
    $expectedUserGuard = " OR current_user <> $expectedUserSql"
  }
  $auditDetail = [ordered]@{
    runId = [string]$Plan.runId
    token = [string]$Plan.token
    roomId = [string]$Plan.room.id
    building = [string]$Plan.building
    seatIds = @($Plan.room.seatIds)
    accounts = @(
      $Plan.accounts | ForEach-Object {
        [ordered]@{
          role = [string]$_.role
          username = [string]$_.username
        }
      }
    )
  } | ConvertTo-Json -Compress -Depth 6
  $runId = ConvertTo-CampusFixtureSqlLiteral ([string]$Plan.runId)
  $auditType = ConvertTo-CampusFixtureSqlLiteral $script:CampusFixtureAuditResourceType

  return @"
BEGIN;
SET LOCAL lock_timeout = '10000';
SET LOCAL statement_timeout = '35000';
DO `$guard`$
BEGIN
  IF current_database() <> 'campus_smoke'
     OR COALESCE(host(inet_server_addr()), '') <> '127.0.0.1'
     OR COALESCE(inet_server_port(), 0) <> 5432$expectedUserGuard THEN
    RAISE EXCEPTION 'unsafe fixture database target';
  END IF;
END
`$guard`$;
SELECT pg_advisory_xact_lock(hashtext('campus_smoke:m3-e2e-fixture'));
DO `$fixture`$
BEGIN
  IF (SELECT count(*) FROM identity_account WHERE username IN ('student1','dispatcher','tech1','tech2','sysadmin','deptreview','venuereview')) <> 7 THEN
    RAISE EXCEPTION 'fixture seed accounts are incomplete';
  END IF;
END
`$fixture`$;
$($accountSql.ToString())
INSERT INTO seat_building(name) VALUES ($building);
INSERT INTO seat_room(id,name,department,open_hour,close_hour,building,floor,room_number,weekdays,enabled,retired)
VALUES ($roomId,$roomName,$department,8,22,$building,$([int]$Plan.room.floor),$roomNumber,127,true,false);
INSERT INTO seat_catalog(id,room_id,label,outlet,enabled,retired) VALUES
  ($(Get-CampusFixtureListSql -Values @($Plan.room.seatIds[0])),$roomId,'A01','FIXED',true,false),
  ($(Get-CampusFixtureListSql -Values @($Plan.room.seatIds[1])),$roomId,'A02','RAIL',true,false);
INSERT INTO seat_room_manager(room_id,username) VALUES ($roomId,$admin);
INSERT INTO audit_event(actor,action,resource_type,resource_id,detail)
VALUES ('m3-e2e-fixture','PREPARED',$auditType,$runId,`$detail`$$auditDetail`$detail`$);
COMMIT;
SELECT 'PREPARED';
"@
}

function Get-CampusFixtureValidationSql {
  param(
    [Parameter(Mandatory = $true)]
    $Plan
  )
  $usernames = Get-CampusFixtureListSql -Values @(
    $Plan.accounts | ForEach-Object { [string]$_.username }
  )
  $seatIds = Get-CampusFixtureListSql -Values @($Plan.room.seatIds)
  $roomId = ConvertTo-CampusFixtureSqlLiteral ([string]$Plan.room.id)
  $building = ConvertTo-CampusFixtureSqlLiteral ([string]$Plan.building)
  $admin = ConvertTo-CampusFixtureSqlLiteral (
    [string](@($Plan.accounts | Where-Object { $_.role -ceq "admin" })[0].username)
  )
  $dispatcher = ConvertTo-CampusFixtureSqlLiteral (
    [string](@($Plan.accounts | Where-Object { $_.role -ceq "dispatcher" })[0].username)
  )
  $techA = ConvertTo-CampusFixtureSqlLiteral (
    [string](@($Plan.accounts | Where-Object { $_.role -ceq "technicianA" })[0].username)
  )
  $techB = ConvertTo-CampusFixtureSqlLiteral (
    [string](@($Plan.accounts | Where-Object { $_.role -ceq "technicianB" })[0].username)
  )
  $reporterA = ConvertTo-CampusFixtureSqlLiteral (
    [string](@($Plan.accounts | Where-Object { $_.role -ceq "reporterA" })[0].username)
  )
  $runId = ConvertTo-CampusFixtureSqlLiteral ([string]$Plan.runId)
  $auditType = ConvertTo-CampusFixtureSqlLiteral $script:CampusFixtureAuditResourceType

  return @"
SELECT json_build_object(
  'accountCount',(SELECT count(*) FROM identity_account WHERE username IN $usernames),
  'usernames',(SELECT json_agg(username ORDER BY username) FROM identity_account WHERE username IN $usernames),
  'studentCount',(SELECT count(*) FROM identity_account WHERE username IN $usernames AND role='STUDENT'),
  'staffCount',(SELECT count(*) FROM identity_account WHERE username IN $usernames AND role='STAFF'),
  'roomMatch',EXISTS(SELECT 1 FROM seat_room WHERE id=$roomId AND department='CS' AND building=$building AND enabled AND NOT retired),
  'seatCount',(SELECT count(*) FROM seat_catalog WHERE room_id=$roomId AND id IN $seatIds AND enabled AND NOT retired),
  'managerMatch',EXISTS(SELECT 1 FROM seat_room_manager WHERE room_id=$roomId AND username=$admin),
  'dispatcherPermission',EXISTS(SELECT 1 FROM identity_effective_permission WHERE username=$dispatcher AND permission='REPAIR_DISPATCH'),
  'techAPermission',EXISTS(SELECT 1 FROM identity_effective_permission WHERE username=$techA AND permission='REPAIR_WORK'),
  'techBPermission',EXISTS(SELECT 1 FROM identity_effective_permission WHERE username=$techB AND permission='REPAIR_WORK'),
  'adminPermission',EXISTS(SELECT 1 FROM identity_effective_permission WHERE username=$admin AND permission='AUTH_MANAGE'),
  'reporterPermissions',(SELECT count(DISTINCT permission) FROM identity_effective_permission WHERE username=$reporterA AND permission IN ('SEAT_BOOK','ROOM_APPLY')),
  'grantAccountCount',(SELECT count(DISTINCT username) FROM access_grant WHERE username IN $usernames),
  'auditCount',(SELECT count(*) FROM audit_event WHERE resource_type=$auditType AND resource_id=$runId AND action='PREPARED'),
  'accountPermissions',(SELECT COALESCE(json_object_agg(u.username, COALESCE(p.perms, '[]'::json)), '{}'::json)
    FROM (SELECT username FROM identity_account WHERE username IN $usernames) u
    LEFT JOIN (
      SELECT username, json_agg(DISTINCT permission ORDER BY permission) AS perms
      FROM identity_effective_permission
      WHERE username IN $usernames
      GROUP BY username
    ) p ON p.username = u.username)
)::text;
"@
}

function Assert-CampusFixtureDatabaseValidation {
  param(
    [Parameter(Mandatory = $true)]
    $ProcessResult,
    [Parameter(Mandatory = $true)]
    $Plan
  )
  if ($null -eq $ProcessResult -or $ProcessResult.ExitCode -ne 0) {
    throw "Fixture database validation failed."
  }
  try {
    $value = ([string]$ProcessResult.StdOut).Trim() | ConvertFrom-Json -ErrorAction Stop
  } catch {
    throw "Fixture database validation failed."
  }
  $expectedNames = @(
    $Plan.accounts | ForEach-Object { [string]$_.username } | Sort-Object
  )
  $actualNames = @($value.usernames | ForEach-Object { [string]$_ } | Sort-Object)
  if (@($value.PSObject.Properties.Name).Count -ne 15 -or
      [int]$value.accountCount -ne 8 -or
      ($actualNames -join "`n") -cne ($expectedNames -join "`n") -or
      [int]$value.studentCount -ne 2 -or
      [int]$value.staffCount -ne 6 -or
      $value.roomMatch -ne $true -or
      [int]$value.seatCount -ne 2 -or
      $value.managerMatch -ne $true -or
      $value.dispatcherPermission -ne $true -or
      $value.techAPermission -ne $true -or
      $value.techBPermission -ne $true -or
      $value.adminPermission -ne $true -or
      [int]$value.reporterPermissions -ne 2 -or
      [int]$value.grantAccountCount -ne 6 -or
      [int]$value.auditCount -ne 1 -or
      $null -eq $value.accountPermissions) {
    throw "Fixture database validation failed."
  }
  foreach ($account in @($Plan.accounts)) {
    $prop = $value.accountPermissions.PSObject.Properties[[string]$account.username]
    if ($null -eq $prop) {
      throw "Fixture database validation failed."
    }
    $actualPerms = @($prop.Value | ForEach-Object { [string]$_ } | Sort-Object)
    $expectedPerms = @($account.permissions | ForEach-Object { [string]$_ } | Sort-Object)
    if (($actualPerms -join "`n") -cne ($expectedPerms -join "`n")) {
      throw "Fixture database validation failed."
    }
  }
  return $value
}

function Get-CampusFixtureInventory {
  param(
    [Parameter(Mandatory = $true)]
    $Context,
    [scriptblock]$ProcessExecutor
  )
  $Plan = $Context.Plan
  $usernames = Get-CampusFixtureListSql -Values @(
    $Plan.accounts | ForEach-Object { [string]$_.username }
  )
  $roomId = ConvertTo-CampusFixtureSqlLiteral ([string]$Plan.room.id)
  $building = ConvertTo-CampusFixtureSqlLiteral ([string]$Plan.building)
  $runId = ConvertTo-CampusFixtureSqlLiteral ([string]$Plan.runId)
  $auditType = ConvertTo-CampusFixtureSqlLiteral $script:CampusFixtureAuditResourceType
  $query = @"
SELECT json_build_object(
  'accountCount',(SELECT count(*) FROM identity_account WHERE username IN $usernames),
  'buildingCount',(SELECT count(*) FROM seat_building WHERE name=$building),
  'roomCount',(SELECT count(*) FROM seat_room WHERE id=$roomId),
  'seatCount',(SELECT count(*) FROM seat_catalog WHERE room_id=$roomId),
  'auditCount',(SELECT count(*) FROM audit_event WHERE resource_type=$auditType AND resource_id=$runId),
  'preparedAuditCount',(SELECT count(*) FROM audit_event WHERE resource_type=$auditType AND resource_id=$runId AND action='PREPARED'),
  'finalizedAuditCount',(SELECT count(*) FROM audit_event WHERE resource_type=$auditType AND resource_id=$runId AND action='FINALIZED')
)::text;
"@
  $result = Invoke-CampusFixturePsql -Purpose "Inventory" -Context $Context `
    -Sql $query -TimeoutSeconds 60 -ProcessExecutor $ProcessExecutor
  if ($null -eq $result -or $result.ExitCode -ne 0) {
    throw "Fixture inventory verification failed."
  }
  try {
    return ([string]$result.StdOut).Trim() | ConvertFrom-Json -ErrorAction Stop
  } catch {
    throw "Fixture inventory verification failed."
  }
}

function Get-CampusFixtureFinalizeSql {
  param(
    [Parameter(Mandatory = $true)]
    $Plan,
    [string]$ExpectedUser = ""
  )
  $usernames = Get-CampusFixtureListSql -Values @(
    $Plan.accounts | ForEach-Object { [string]$_.username }
  )
  $seatIds = Get-CampusFixtureListSql -Values @($Plan.room.seatIds)
  $roomId = ConvertTo-CampusFixtureSqlLiteral ([string]$Plan.room.id)
  $building = ConvertTo-CampusFixtureSqlLiteral ([string]$Plan.building)
  $runId = ConvertTo-CampusFixtureSqlLiteral ([string]$Plan.runId)
  $auditType = ConvertTo-CampusFixtureSqlLiteral $script:CampusFixtureAuditResourceType
  $expectedUserGuard = ""
  if (-not [string]::IsNullOrWhiteSpace($ExpectedUser)) {
    $expectedUserSql = ConvertTo-CampusFixtureSqlLiteral $ExpectedUser
    $expectedUserGuard = " OR current_user <> $expectedUserSql"
  }
  $summary = [ordered]@{
    runId = [string]$Plan.runId
    accounts = @($Plan.accounts | ForEach-Object { [string]$_.username })
    roomId = [string]$Plan.room.id
    retainedAudit = $true
  } | ConvertTo-Json -Compress -Depth 4
  return @"
BEGIN;
SET LOCAL lock_timeout = '10000';
SET LOCAL statement_timeout = '35000';
DO `$guard`$
BEGIN
  IF current_database() <> 'campus_smoke'
     OR COALESCE(host(inet_server_addr()), '') <> '127.0.0.1'
     OR COALESCE(inet_server_port(), 0) <> 5432$expectedUserGuard THEN
    RAISE EXCEPTION 'unsafe fixture database target';
  END IF;
END
`$guard`$;
SELECT pg_advisory_xact_lock(hashtext('campus_smoke:m3-e2e-fixture'));
DO `$fixture`$
DECLARE
  dependencies bigint;
BEGIN
  IF NOT EXISTS(SELECT 1 FROM audit_event WHERE resource_type=$auditType AND resource_id=$runId AND action='PREPARED') THEN
    RAISE EXCEPTION 'fixture ownership audit missing';
  END IF;
  IF EXISTS(SELECT 1 FROM audit_event WHERE resource_type=$auditType AND resource_id=$runId AND action='FINALIZED') THEN
    RAISE EXCEPTION 'fixture already finalized';
  END IF;
  SELECT
    (SELECT count(*) FROM repair_order WHERE room_id=$roomId OR reporter IN $usernames OR technician IN $usernames)
    + (SELECT count(*) FROM repair_step WHERE actor IN $usernames)
    + (SELECT count(*) FROM room_application WHERE room_id=$roomId OR applicant IN $usernames)
    + (SELECT count(*) FROM room_application_step WHERE actor IN $usernames)
    + (SELECT count(*) FROM seat_reservation WHERE seat_id IN $seatIds OR username IN $usernames)
    + (SELECT count(*) FROM seat_room_hold WHERE room_id=$roomId)
    + (SELECT count(*) FROM seat_repair_block WHERE room_id=$roomId)
    + (SELECT count(*) FROM seat_hold_attempt WHERE room_id=$roomId)
    + (SELECT count(*) FROM seat_cancelled_source WHERE room_id=$roomId)
  INTO dependencies;
  IF dependencies <> 0 THEN
    RAISE EXCEPTION 'fixture has retained business data';
  END IF;
END
`$fixture`$;
DELETE FROM spring_session_attributes
WHERE session_primary_id IN (SELECT primary_id FROM spring_session WHERE principal_name IN $usernames);
DELETE FROM spring_session WHERE principal_name IN $usernames;
DELETE FROM notification_outbox WHERE username IN $usernames;
DELETE FROM notification_contact WHERE username IN $usernames;
DELETE FROM seat_room_manager WHERE room_id=$roomId;
DELETE FROM access_grant WHERE username IN $usernames;
DELETE FROM seat_room_code WHERE room_id=$roomId;
DELETE FROM seat_catalog WHERE room_id=$roomId AND id IN $seatIds;
DELETE FROM seat_room WHERE id=$roomId;
DELETE FROM seat_building WHERE name=$building;
DELETE FROM identity_account WHERE username IN $usernames;
DO `$fixture`$
BEGIN
  IF EXISTS(SELECT 1 FROM identity_account WHERE username IN $usernames)
     OR EXISTS(SELECT 1 FROM access_grant WHERE username IN $usernames)
     OR EXISTS(SELECT 1 FROM spring_session WHERE principal_name IN $usernames)
     OR EXISTS(SELECT 1 FROM seat_catalog WHERE room_id=$roomId)
     OR EXISTS(SELECT 1 FROM seat_room WHERE id=$roomId)
     OR EXISTS(SELECT 1 FROM seat_building WHERE name=$building) THEN
    RAISE EXCEPTION 'fixture cleanup incomplete';
  END IF;
END
`$fixture`$;
INSERT INTO audit_event(actor,action,resource_type,resource_id,detail)
VALUES ('m3-e2e-fixture','FINALIZED',$auditType,$runId,`$detail`$$summary`$detail`$);
COMMIT;
SELECT 'FINALIZED';
"@
}

function Invoke-CampusFixturePrepare {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Root,
    [Parameter(Mandatory = $true)]
    [string]$StatePath,
    [switch]$AllowDatabaseWrites,
    [scriptblock]$ProcessExecutor
  )

  Assert-DatabaseWriteAuthorization -AllowDatabaseWrites:$AllowDatabaseWrites
  $context = Get-CampusFixtureContext -Root $Root -StatePath $StatePath
  $runLock = $null
  $databaseLock = $null
  try {
    $runLock = Enter-CampusRunLock -Root $context.Root
    if (Test-Path -LiteralPath $context.ManifestPath -PathType Leaf) {
      throw "A fixture manifest already exists for this verification state."
    }
    $databaseLock = Enter-CampusFixtureDatabaseLock -TargetDatabase $context.Target
    [void](Assert-CampusFixtureDatabaseIdentity -Context $context -ProcessExecutor $ProcessExecutor)
    $existing = Get-CampusFixtureInventory -Context $context -ProcessExecutor $ProcessExecutor
    if ([int]$existing.accountCount -ne 0 -or
        [int]$existing.buildingCount -ne 0 -or
        [int]$existing.roomCount -ne 0 -or
        [int]$existing.seatCount -ne 0 -or
        [int]$existing.auditCount -ne 0) {
      throw "Fixture data already exists for this run and must be recovered before preparing."
    }

    $manifest = New-CampusFixtureManifest -Plan $context.Plan -Lifecycle "PREPARING"
    Write-CampusFixtureManifest -Path $context.ManifestPath -Manifest $manifest
    try {
      $prepareResult = Invoke-CampusFixturePsql -Purpose "Prepare" -Context $context `
        -Sql (Get-CampusFixturePrepareSql -Plan $context.Plan -ExpectedUser $context.Config["CAMPUS_SMOKE_DB_USER"]) -TimeoutSeconds 45 `
        -ProcessExecutor $ProcessExecutor
      if ($null -eq $prepareResult -or $prepareResult.ExitCode -ne 0 -or
          ([string]$prepareResult.StdOut).Trim() -cne "PREPARED") {
        throw "Fixture preparation failed."
      }
      $validationResult = Invoke-CampusFixturePsql -Purpose "Validate" -Context $context `
        -Sql (Get-CampusFixtureValidationSql -Plan $context.Plan) -TimeoutSeconds 15 `
        -ProcessExecutor $ProcessExecutor
      [void](Assert-CampusFixtureDatabaseValidation -ProcessResult $validationResult -Plan $context.Plan)
      $manifest = New-CampusFixtureManifest -Plan $context.Plan -Lifecycle "READY" -Succeeded $true
      Write-CampusFixtureManifest -Path $context.ManifestPath -Manifest $manifest
      return $manifest
    } catch {
      $failed = New-CampusFixtureManifest -Plan $context.Plan -Lifecycle "FAILED" `
        -Succeeded $false -Failure "Fixture preparation did not complete safely."
      try {
        Write-CampusFixtureManifest -Path $context.ManifestPath -Manifest $failed
      } catch {
        throw "Fixture preparation failed and its recovery manifest could not be saved."
      }
      throw "Fixture preparation failed."
    }
  } finally {
    if ($databaseLock) {
      Exit-CampusFixtureDatabaseLock -Lock $databaseLock
    }
    if ($runLock) {
      Exit-CampusRunLock -Lock $runLock
    }
  }
}

function Invoke-CampusFixtureValidate {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Root,
    [Parameter(Mandatory = $true)]
    [string]$StatePath,
    [scriptblock]$ProcessExecutor
  )

  $context = Get-CampusFixtureContext -Root $Root -StatePath $StatePath
  $runLock = $null
  try {
    $runLock = Enter-CampusRunLock -Root $context.Root
    $manifest = Read-CampusFixtureManifest -Path $context.ManifestPath `
      -ExpectedRunId ([string]$context.State.runId) -ExpectedRepoRoot $context.Root `
      -AllowedLifecycles @("READY")
    [void](Assert-CampusFixtureDatabaseIdentity -Context $context -ProcessExecutor $ProcessExecutor)
    $result = Invoke-CampusFixturePsql -Purpose "Validate" -Context $context `
      -Sql (Get-CampusFixtureValidationSql -Plan $context.Plan) -TimeoutSeconds 15 `
      -ProcessExecutor $ProcessExecutor
    $validated = Assert-CampusFixtureDatabaseValidation -ProcessResult $result -Plan $context.Plan
    return [pscustomobject]@{
      Manifest = $manifest
      Database = $validated
    }
  } finally {
    if ($runLock) {
      Exit-CampusRunLock -Lock $runLock
    }
  }
}

function Invoke-CampusFixtureFinalize {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Root,
    [Parameter(Mandatory = $true)]
    [string]$StatePath,
    [switch]$AllowDatabaseWrites,
    [scriptblock]$ProcessExecutor
  )

  Assert-DatabaseWriteAuthorization -AllowDatabaseWrites:$AllowDatabaseWrites
  $context = Get-CampusFixtureContext -Root $Root -StatePath $StatePath
  $runLock = $null
  $databaseLock = $null
  try {
    $runLock = Enter-CampusRunLock -Root $context.Root
    $manifest = Read-CampusFixtureManifest -Path $context.ManifestPath `
      -ExpectedRunId ([string]$context.State.runId) -ExpectedRepoRoot $context.Root `
      -AllowedLifecycles @("READY", "FAILED")
    $databaseLock = Enter-CampusFixtureDatabaseLock -TargetDatabase $context.Target
    [void](Assert-CampusFixtureDatabaseIdentity -Context $context -ProcessExecutor $ProcessExecutor)

    $manifest = New-CampusFixtureManifest -Plan $context.Plan -Lifecycle "FINALIZING"
    Write-CampusFixtureManifest -Path $context.ManifestPath -Manifest $manifest
    $result = Invoke-CampusFixturePsql -Purpose "Finalize" -Context $context `
      -Sql (Get-CampusFixtureFinalizeSql -Plan $context.Plan -ExpectedUser $context.Config["CAMPUS_SMOKE_DB_USER"]) -TimeoutSeconds 45 `
      -ProcessExecutor $ProcessExecutor
    if ($null -eq $result -or $result.ExitCode -ne 0 -or
        ([string]$result.StdOut).Trim() -cne "FINALIZED") {
      $failed = New-CampusFixtureManifest -Plan $context.Plan -Lifecycle "FAILED" `
        -Succeeded $false -Failure "Fixture finalization was blocked or failed."
      Write-CampusFixtureManifest -Path $context.ManifestPath -Manifest $failed
      throw "Fixture finalization failed. The manifest was preserved."
    }
    Remove-Item -LiteralPath $context.ManifestPath -Force -ErrorAction Stop
    return [pscustomobject]@{
      runId = [string]$context.State.runId
      finalized = $true
      retainedAudit = $true
    }
  } finally {
    if ($databaseLock) {
      Exit-CampusFixtureDatabaseLock -Lock $databaseLock
    }
    if ($runLock) {
      Exit-CampusRunLock -Lock $runLock
    }
  }
}

function Invoke-CampusFixtureRecovery {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Root,
    [Parameter(Mandatory = $true)]
    [string]$StatePath,
    [scriptblock]$ProcessExecutor
  )

  $context = Get-CampusFixtureContext -Root $Root -StatePath $StatePath
  $runLock = $null
  $databaseLock = $null
  try {
    $runLock = Enter-CampusRunLock -Root $context.Root
    $databaseLock = Enter-CampusFixtureDatabaseLock -TargetDatabase $context.Target
    [void](Assert-CampusFixtureDatabaseIdentity -Context $context -ProcessExecutor $ProcessExecutor)
    $inventory = Get-CampusFixtureInventory -Context $context -ProcessExecutor $ProcessExecutor
    $hasOwnedData = [int]$inventory.accountCount -gt 0 -or
      [int]$inventory.buildingCount -gt 0 -or
      [int]$inventory.roomCount -gt 0 -or
      [int]$inventory.seatCount -gt 0

    if (-not (Test-Path -LiteralPath $context.ManifestPath -PathType Leaf)) {
      if (-not $hasOwnedData -and [int]$inventory.auditCount -eq 0) {
        return [pscustomobject]@{
          recovered = $false
          manifestPath = $null
          lifecycle = "ABSENT"
        }
      }
      $manifest = New-CampusFixtureManifest -Plan $context.Plan -Lifecycle "PREPARING"
    } else {
      $manifest = Read-CampusFixtureManifest -Path $context.ManifestPath `
        -ExpectedRunId ([string]$context.State.runId) -ExpectedRepoRoot $context.Root
    }

    if ($hasOwnedData) {
      $validationResult = Invoke-CampusFixturePsql -Purpose "Validate" -Context $context `
        -Sql (Get-CampusFixtureValidationSql -Plan $context.Plan) -TimeoutSeconds 15 `
        -ProcessExecutor $ProcessExecutor
      [void](Assert-CampusFixtureDatabaseValidation -ProcessResult $validationResult -Plan $context.Plan)
      if ([string]$manifest.lifecycle -in @("PREPARING", "FINALIZING", "FAILED")) {
        $manifest = New-CampusFixtureManifest -Plan $context.Plan -Lifecycle "READY" -Succeeded $true
      }
      Write-CampusFixtureManifest -Path $context.ManifestPath -Manifest $manifest
      return [pscustomobject]@{
        recovered = $true
        manifestPath = $context.ManifestPath
        lifecycle = [string]$manifest.lifecycle
      }
    }

    if ([int]$inventory.preparedAuditCount -gt 0 -and [int]$inventory.finalizedAuditCount -gt 0) {
      if (Test-Path -LiteralPath $context.ManifestPath -PathType Leaf) {
        Remove-Item -LiteralPath $context.ManifestPath -Force
      }
      return [pscustomobject]@{
        recovered = $true
        manifestPath = $null
        lifecycle = "FINALIZED"
      }
    }
    throw "Fixture recovery found an incomplete ownership record."
  } finally {
    if ($databaseLock) {
      Exit-CampusFixtureDatabaseLock -Lock $databaseLock
    }
    if ($runLock) {
      Exit-CampusRunLock -Lock $runLock
    }
  }
}

function Invoke-CampusFixtureHttpProbe {
  param(
    [Parameter(Mandatory = $true)]
    $Context
  )
  $python = Get-Command python.exe -CommandType Application -ErrorAction SilentlyContinue |
    Select-Object -First 1
  if (-not $python) {
    throw "python.exe is required for the fixture HTTP probe."
  }
  $probe = Join-Path $PSScriptRoot "fixture-http-probe.py"
  if (-not (Test-Path -LiteralPath $probe -PathType Leaf)) {
    throw "Fixture HTTP probe is missing."
  }
  $environment = New-CampusSystemEnvironment -ExecutablePath $python.Source
  $environment["CAMPUS_DEMO_PASSWORD"] = $Context.Config["CAMPUS_DEMO_PASSWORD"]
  $environment["CAMPUS_FIXTURE_MANIFEST"] = $Context.ManifestPath
  $environment["CAMPUS_WEB_PORT"] = "5176"
  $environment["PYTHONIOENCODING"] = "utf-8"
  $arguments = (ConvertTo-WindowsCommandLineArgument $probe)
  $result = Invoke-IsolatedProcess -FileName $python.Source -Arguments $arguments `
    -WorkingDirectory $Context.Root -Environment $environment -TimeoutSeconds 60
  if ($null -eq $result -or $result.ExitCode -ne 0) {
    throw "Fixture HTTP validation failed."
  }
  try {
    return ([string]$result.StdOut).Trim() | ConvertFrom-Json -ErrorAction Stop
  } catch {
    throw "Fixture HTTP validation failed."
  }
}
