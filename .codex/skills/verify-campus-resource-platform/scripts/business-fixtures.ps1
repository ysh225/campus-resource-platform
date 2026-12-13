$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "fixtures.ps1")
. (Join-Path $PSScriptRoot "business-state.ps1")

function Get-CampusBusinessContext {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Root,
    [Parameter(Mandatory = $true)]
    [string]$StatePath
  )

  $normalizedRoot = Get-NormalizedCampusRoot -Root $Root
  $fullStatePath = [IO.Path]::GetFullPath($StatePath)
  $fixtureManifestPath = Get-CampusFixtureManifestPath -StatePath $fullStatePath
  $fixtureManifest = Read-CampusFixtureManifest -Path $fixtureManifestPath `
    -ExpectedRepoRoot $normalizedRoot -AllowedLifecycles @("READY")
  if (Test-Path -LiteralPath $fullStatePath -PathType Leaf) {
    $state = Read-CampusRunState -StatePath $fullStatePath -ExpectedRepoRoot $normalizedRoot
    if ([string]$state.runId -cne [string]$fixtureManifest.runId) {
      throw "Fixture manifest belongs to another verification run."
    }
  }
  $allowed = @(
    "CAMPUS_SMOKE_DB_URL",
    "CAMPUS_SMOKE_DB_USER",
    "CAMPUS_SMOKE_DB_PASSWORD",
    "CAMPUS_DEMO_PASSWORD"
  )
  $config = Read-CampusEnvValues -Root $normalizedRoot -AllowedKeys $allowed -RequiredKeys $allowed
  $target = Resolve-SafeTestJdbcUrl -JdbcUrl $config["CAMPUS_SMOKE_DB_URL"]
  if ([string]$fixtureManifest.targetDatabase.host -cne $target.Host -or
      [int]$fixtureManifest.targetDatabase.port -ne $target.Port -or
      [string]$fixtureManifest.targetDatabase.databaseName -cne $target.DatabaseName) {
    throw "Business fixture database configuration does not match the Fixture manifest."
  }
  $plan = New-CampusBusinessPlan -Root $normalizedRoot -StatePath $fullStatePath `
    -FixtureManifest $fixtureManifest
  return [pscustomobject]@{
    Root = $normalizedRoot
    StatePath = $fullStatePath
    FixtureManifestPath = $fixtureManifestPath
    FixtureManifest = $fixtureManifest
    BusinessManifestPath = Get-CampusBusinessManifestPath -StatePath $fullStatePath
    ObservationsPath = Get-CampusBusinessObservationsPath -StatePath $fullStatePath
    Config = $config
    Target = $target
    Plan = $plan
  }
}

function Assert-CampusBusinessDatabaseIdentity {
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

function Get-CampusBusinessInventorySql {
  param(
    [Parameter(Mandatory = $true)]
    $Context
  )
  $plan = $Context.Plan
  $usernames = Get-CampusFixtureListSql -Values @($plan.fixture.usernames)
  $seatIds = Get-CampusFixtureListSql -Values @($plan.fixture.seatIds)
  $roomId = ConvertTo-CampusFixtureSqlLiteral ([string]$plan.fixture.roomId)
  $runId = ConvertTo-CampusFixtureSqlLiteral ([string]$plan.runId)
  $auditType = ConvertTo-CampusFixtureSqlLiteral $script:CampusFixtureAuditResourceType
  $ownedOrderPredicate = "reporter IN $usernames OR COALESCE(technician,'') IN $usernames OR room_id=$roomId"
  $ownedApplicationPredicate = "applicant IN $usernames OR room_id=$roomId"
  $ownedSeatPredicate = "seat_id IN (SELECT id FROM seat_catalog WHERE room_id=$roomId AND id IN $seatIds)"
  $ownedReservationPredicate = "username IN $usernames OR $ownedSeatPredicate"
  $ownedApplications = "(SELECT id FROM room_application WHERE $ownedApplicationPredicate)"
  $ownedOrders = "(SELECT id FROM repair_order WHERE $ownedOrderPredicate)"

  return @"
SELECT json_build_object(
  'repairOrders', COALESCE((
    SELECT json_agg(json_build_object(
      'id',id::text,'reference',reference,'status',status,
      'reporter',reporter,'technician',technician,'roomId',room_id
    ) ORDER BY id) FROM repair_order WHERE $ownedOrderPredicate
  ),'[]'::json),
  'repairSteps', COALESCE((
    SELECT json_agg(seq ORDER BY seq) FROM repair_step WHERE order_id IN $ownedOrders
  ),'[]'::json),
  'repairCommands', COALESCE((
    SELECT json_agg(json_build_object(
      'orderId',order_id::text,'operation',operation,'completed',completed_at IS NOT NULL
    ) ORDER BY order_id,operation) FROM repair_command WHERE order_id IN $ownedOrders
  ),'[]'::json),
  'repairEscalations', COALESCE((
    SELECT json_agg(json_build_object(
      'orderId',order_id::text,'cycle',cycle,'notified',notified_at IS NOT NULL
    ) ORDER BY order_id,cycle) FROM repair_escalation WHERE order_id IN $ownedOrders
  ),'[]'::json),
  'roomApplications', COALESCE((
    SELECT json_agg(json_build_object(
      'id',id::text,'reference',reference,'status',status,
      'applicant',applicant,'roomId',room_id
    ) ORDER BY id) FROM room_application WHERE $ownedApplicationPredicate
  ),'[]'::json),
  'applicationSteps', COALESCE((
    SELECT json_agg(seq ORDER BY seq) FROM room_application_step WHERE application_id IN $ownedApplications
  ),'[]'::json),
  'reservations', COALESCE((
    SELECT json_agg(json_build_object(
      'id',b.id::text,'reference',b.reference,
      'status',CASE WHEN b.repair_ticket IS NOT NULL THEN 'CANCELLED_REPAIR'
                    WHEN b.missed_at IS NOT NULL THEN 'MISSED'
                    WHEN b.checked_in_at IS NOT NULL THEN 'CHECKED_IN'
                    ELSE 'RESERVED' END,
      'username',b.username,'seatId',b.seat_id
    ) ORDER BY b.id)
    FROM seat_reservation b WHERE $ownedReservationPredicate
  ),'[]'::json),
  'roomHolds', COALESCE((
    SELECT json_agg(json_build_object(
      'applicationId',application_id::text,'roomId',room_id,'released',released_at IS NOT NULL
    ) ORDER BY application_id)
    FROM seat_room_hold WHERE room_id=$roomId OR application_id IN $ownedApplications
  ),'[]'::json),
  'repairBlocks', COALESCE((
    SELECT json_agg(json_build_object(
      'ticketId',ticket_id::text,'roomId',room_id,'released',released_at IS NOT NULL
    ) ORDER BY ticket_id)
    FROM seat_repair_block WHERE room_id=$roomId OR ticket_id IN $ownedOrders
  ),'[]'::json),
  'affectedApplications', COALESCE((
    SELECT json_agg(json_build_object(
      'ticketId',ticket_id::text,'applicationId',application_id::text
    ) ORDER BY ticket_id,application_id)
    FROM seat_repair_affected_application
    WHERE ticket_id IN $ownedOrders OR application_id IN $ownedApplications
  ),'[]'::json),
  'holdAttempts', COALESCE((
    SELECT json_agg(json_build_object(
      'attemptId',attempt_id::text,'applicationId',application_id::text,'roomId',room_id
    ) ORDER BY attempt_id)
    FROM seat_hold_attempt WHERE room_id=$roomId OR application_id IN $ownedApplications
  ),'[]'::json),
  'cancelledSources', COALESCE((
    SELECT json_agg(json_build_object(
      'kind',kind,'sourceId',source_id::text,'roomId',room_id
    ) ORDER BY kind,source_id)
    FROM seat_cancelled_source
    WHERE room_id=$roomId
       OR (kind='APPLICATION' AND source_id IN $ownedApplications)
       OR (kind='REPAIR' AND source_id IN $ownedOrders)
  ),'[]'::json),
  'notifications', COALESCE((
    SELECT json_agg(json_build_object(
      'id',id,'businessKey',business_key,'status',status
    ) ORDER BY id)
    FROM notification_outbox
    WHERE username IN $usernames
       OR EXISTS (
         SELECT 1 FROM repair_order ro
         WHERE ro.id IN $ownedOrders
           AND (business_key LIKE 'repair:' || ro.id::text || ':%'
             OR business_key LIKE 'M3:' || ro.id::text || ':%')
       )
       OR EXISTS (
         SELECT 1 FROM room_application ra
         WHERE ra.id IN $ownedApplications
           AND business_key LIKE 'room-app:' || ra.id::text || ':%'
       )
  ),'[]'::json),
  'foreignReferences', COALESCE((
    SELECT json_agg(json_build_object('type',type,'id',id,'reason',reason) ORDER BY type,id)
    FROM (
      SELECT 'repair_order'::text AS type,id::text AS id,
             'fixture user used outside fixture room'::text AS reason
      FROM repair_order
      WHERE (reporter IN $usernames OR COALESCE(technician,'') IN $usernames) AND room_id<>$roomId
      UNION ALL
      SELECT 'repair_order',id::text,'foreign actor in fixture room repair'
      FROM repair_order
      WHERE room_id=$roomId AND (reporter NOT IN $usernames OR (technician IS NOT NULL AND technician NOT IN $usernames))
      UNION ALL
      SELECT 'repair_step',seq::text,'foreign actor in owned repair step'
      FROM repair_step
      WHERE order_id IN $ownedOrders AND actor NOT IN $usernames AND actor <> 'system'
      UNION ALL
      SELECT 'repair_step',seq::text,'fixture actor in foreign repair step'
      FROM repair_step
      WHERE order_id NOT IN $ownedOrders AND actor IN $usernames
      UNION ALL
      SELECT 'room_application',id::text,'fixture user used outside fixture room'
      FROM room_application
      WHERE applicant IN $usernames AND room_id<>$roomId
      UNION ALL
      SELECT 'room_application',id::text,'foreign applicant in fixture room'
      FROM room_application
      WHERE room_id=$roomId AND applicant NOT IN $usernames
      UNION ALL
      SELECT 'room_application_step',seq::text,'foreign actor in owned application step'
      FROM room_application_step
      WHERE application_id IN $ownedApplications AND actor NOT IN $usernames AND actor <> 'system'
      UNION ALL
      SELECT 'room_application_step',seq::text,'fixture actor in foreign application step'
      FROM room_application_step
      WHERE application_id NOT IN $ownedApplications AND actor IN $usernames
      UNION ALL
      SELECT 'seat_reservation',id::text,'fixture user reserved outside fixture seats'
      FROM seat_reservation
      WHERE username IN $usernames AND seat_id NOT IN (
        SELECT id FROM seat_catalog WHERE room_id=$roomId AND id IN $seatIds
      )
      UNION ALL
      SELECT 'seat_reservation',id::text,'foreign user reserved fixture seats'
      FROM seat_reservation
      WHERE seat_id IN (SELECT id FROM seat_catalog WHERE room_id=$roomId AND id IN $seatIds)
        AND username NOT IN $usernames
      UNION ALL
      SELECT 'seat_room_hold',application_id::text,'unknown application owns fixture room hold'
      FROM seat_room_hold
      WHERE room_id=$roomId AND application_id NOT IN $ownedApplications
      UNION ALL
      SELECT 'seat_hold_attempt',attempt_id::text,'unknown application owns fixture room attempt'
      FROM seat_hold_attempt
      WHERE room_id=$roomId AND application_id NOT IN $ownedApplications
      UNION ALL
      SELECT 'seat_repair_block',ticket_id::text,'unknown repair owns fixture room block'
      FROM seat_repair_block
      WHERE room_id=$roomId AND ticket_id NOT IN $ownedOrders
      UNION ALL
      SELECT 'seat_repair_affected_application',ticket_id::text || ':' || application_id::text,'foreign affected application linkage'
      FROM seat_repair_affected_application
      WHERE (ticket_id IN $ownedOrders AND application_id NOT IN $ownedApplications)
         OR (application_id IN $ownedApplications AND ticket_id NOT IN $ownedOrders)
      UNION ALL
      SELECT 'seat_cancelled_source',source_id::text,'unknown source owns fixture room fence'
      FROM seat_cancelled_source
      WHERE room_id=$roomId
        AND NOT ((kind='APPLICATION' AND source_id IN $ownedApplications)
              OR (kind='REPAIR' AND source_id IN $ownedOrders))
    ) foreign_rows
  ),'[]'::json),
  'finalizedAuditCount',(
    SELECT count(*) FROM audit_event
    WHERE resource_type=$auditType AND resource_id=$runId AND action='BUSINESS_FINALIZED'
  )
)::text;
"@
}

function Read-CampusBusinessInventory {
  param(
    [Parameter(Mandatory = $true)]
    $Context,
    [scriptblock]$ProcessExecutor
  )
  $result = Invoke-CampusFixturePsql -Purpose "BusinessInventory" -Context $Context `
    -Sql (Get-CampusBusinessInventorySql -Context $Context) -TimeoutSeconds 60 `
    -ProcessExecutor $ProcessExecutor
  if ($null -eq $result -or $result.ExitCode -ne 0) {
    throw "Business inventory verification failed."
  }
  try {
    return ([string]$result.StdOut).Trim() | ConvertFrom-Json -ErrorAction Stop
  } catch {
    throw "Business inventory verification failed."
  }
}

function Invoke-CampusBusinessInventory {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Root,
    [Parameter(Mandatory = $true)]
    [string]$StatePath,
    [string]$ObservationsPath,
    [scriptblock]$ProcessExecutor
  )
  $context = Get-CampusBusinessContext -Root $Root -StatePath $StatePath
  $runLock = $null
  $databaseLock = $null
  try {
    $runLock = Enter-CampusRunLock -Root $context.Root
    $databaseLock = Enter-CampusFixtureDatabaseLock -TargetDatabase $context.Target
    [void](Assert-CampusBusinessDatabaseIdentity -Context $context -ProcessExecutor $ProcessExecutor)
    $inventory = Read-CampusBusinessInventory -Context $context -ProcessExecutor $ProcessExecutor
    $normalized = ConvertTo-CampusBusinessInventoryRecords -Inventory $inventory
    $observationsFile = if ($ObservationsPath) {
      [IO.Path]::GetFullPath($ObservationsPath)
    } else {
      $context.ObservationsPath
    }
    $observations = @(Read-CampusBusinessObservations -Path $observationsFile)
    Assert-CampusBusinessObservationsOwned -Observations $observations -Records $normalized.Records
    if (Test-Path -LiteralPath $context.BusinessManifestPath -PathType Leaf) {
      [void](Read-CampusBusinessManifest -Path $context.BusinessManifestPath -Plan $context.Plan)
    }
    $manifest = New-CampusBusinessManifest -Plan $context.Plan `
      -InventoryRecords $normalized -ForeignReferences $normalized.ForeignReferences `
      -Observations $observations -Lifecycle "INVENTORIED"
    Write-CampusBusinessManifest -Path $context.BusinessManifestPath -Manifest $manifest `
      -Plan $context.Plan
    return $manifest
  } finally {
    if ($databaseLock) {
      Exit-CampusFixtureDatabaseLock -Lock $databaseLock
    }
    if ($runLock) {
      Exit-CampusRunLock -Lock $runLock
    }
  }
}

function Assert-CampusBusinessServicesStopped {
  param(
    [Parameter(Mandatory = $true)]
    $Context,
    [scriptblock]$ProcessStateProbe
  )
  $handoffs = @(Get-CampusHandoffRecords -StatePath $Context.StatePath -ExpectedRepoRoot $Context.Root)
  if ((Test-Path -LiteralPath $Context.StatePath -PathType Leaf) -or
      (Test-Path -LiteralPath (Get-CampusRecoveryPath -StatePath $Context.StatePath) -PathType Leaf) -or
      $handoffs.Count -gt 0) {
    throw "Stop the verification services before business data cleanup."
  }
  $portsFree = if ($ProcessStateProbe) {
    [bool](& $ProcessStateProbe @(8091, 8092, 8093, 8094, 18171, 5176))
  } else {
    try {
      Assert-BackendPortsBindable -Ports @(8091, 8092, 8093, 8094, 18171, 5176)
      $true
    } catch {
      $false
    }
  }
  if (-not $portsFree) {
    throw "Verification ports must be free before business data cleanup."
  }
}

function Get-CampusBusinessUuidListSql {
  param([string[]]$Values = @())
  if (@($Values).Count -eq 0) {
    return "(NULL::uuid)"
  }
  return "(" + ((@($Values) | ForEach-Object {
    (ConvertTo-CampusFixtureSqlLiteral $_) + "::uuid"
  }) -join ",") + ")"
}

function Get-CampusBusinessBigintListSql {
  param([long[]]$Values = @())
  if (@($Values).Count -eq 0) {
    return "(NULL::bigint)"
  }
  return "(" + ((@($Values) | ForEach-Object { [string][long]$_ }) -join ",") + ")"
}

function Get-CampusBusinessFinalizeSql {
  param(
    [Parameter(Mandatory = $true)]
    $Context,
    [Parameter(Mandatory = $true)]
    $Manifest
  )
  $plan = $Context.Plan
  $records = $Manifest.records
  $usernames = @($plan.fixture.usernames)
  $userList = Get-CampusFixtureListSql -Values $usernames
  $roomId = ConvertTo-CampusFixtureSqlLiteral ([string]$plan.fixture.roomId)
  $building = ConvertTo-CampusFixtureSqlLiteral ([string]$plan.fixture.building)
  $seatIds = @($plan.fixture.seatIds)
  $seatList = Get-CampusFixtureListSql -Values $seatIds
  $runId = ConvertTo-CampusFixtureSqlLiteral ([string]$plan.runId)
  $auditType = ConvertTo-CampusFixtureSqlLiteral $script:CampusFixtureAuditResourceType

  $orderIds = @($records.repairOrders | ForEach-Object { [string]$_.id })
  $repairStepIds = @($records.repairSteps | ForEach-Object { [long]$_ })
  $repairCommands = @($records.repairCommands)
  $repairEscalations = @($records.repairEscalations)
  $applicationIds = @($records.roomApplications | ForEach-Object { [string]$_.id })
  $applicationStepIds = @($records.applicationSteps | ForEach-Object { [long]$_ })
  $reservationIds = @($records.reservations | ForEach-Object { [string]$_.id })
  $holdApplicationIds = @($records.roomHolds | ForEach-Object { [string]$_.applicationId })
  $blockIds = @($records.repairBlocks | ForEach-Object { [string]$_.ticketId })
  $affectedApps = @($records.affectedApplications)
  $attemptIds = @($records.holdAttempts | ForEach-Object { [string]$_.attemptId })
  $notificationIds = @($records.notifications | ForEach-Object { [long]$_.id })
  $cancelled = @($records.cancelledSources)

  $orderUuid = Get-CampusBusinessUuidListSql $orderIds
  $repairStepBigint = Get-CampusBusinessBigintListSql $repairStepIds
  $applicationUuid = Get-CampusBusinessUuidListSql $applicationIds
  $applicationStepBigint = Get-CampusBusinessBigintListSql $applicationStepIds
  $reservationUuid = Get-CampusBusinessUuidListSql $reservationIds
  $holdApplicationUuid = Get-CampusBusinessUuidListSql $holdApplicationIds
  $blockUuid = Get-CampusBusinessUuidListSql $blockIds
  $attemptUuid = Get-CampusBusinessUuidListSql $attemptIds
  $notificationBigint = Get-CampusBusinessBigintListSql $notificationIds

  $commandWhere = if ($repairCommands.Count -eq 0) {
    "false"
  } else {
    "(order_id,operation) IN (" + (($repairCommands | ForEach-Object {
      "(" + (ConvertTo-CampusFixtureSqlLiteral ([string]$_.orderId)) + "::uuid," +
        (ConvertTo-CampusFixtureSqlLiteral ([string]$_.operation)) + "::text)"
    }) -join ",") + ")"
  }
  $escalationWhere = if ($repairEscalations.Count -eq 0) {
    "false"
  } else {
    "(order_id,cycle) IN (" + (($repairEscalations | ForEach-Object {
      "(" + (ConvertTo-CampusFixtureSqlLiteral ([string]$_.orderId)) + "::uuid," +
        ([string][int]$_.cycle) + "::integer)"
    }) -join ",") + ")"
  }
  $affectedWhere = if ($affectedApps.Count -eq 0) {
    "false"
  } else {
    "(ticket_id,application_id) IN (" + (($affectedApps | ForEach-Object {
      "(" + (ConvertTo-CampusFixtureSqlLiteral ([string]$_.ticketId)) + "::uuid," +
        (ConvertTo-CampusFixtureSqlLiteral ([string]$_.applicationId)) + "::uuid)"
    }) -join ",") + ")"
  }
  $cancelledWhere = if ($cancelled.Count -eq 0) {
    "false"
  } else {
    "(kind,source_id) IN (" + (($cancelled | ForEach-Object {
      "(" + (ConvertTo-CampusFixtureSqlLiteral ([string]$_.kind)) + "::text," +
        (ConvertTo-CampusFixtureSqlLiteral ([string]$_.sourceId)) + "::uuid)"
    }) -join ",") + ")"
  }
  $expectedUserSql = ConvertTo-CampusFixtureSqlLiteral ([string]$Context.Config["CAMPUS_SMOKE_DB_USER"])
  $ownedOrderPredicate = "reporter IN $userList OR COALESCE(technician,'') IN $userList OR room_id=$roomId"
  $ownedApplicationPredicate = "applicant IN $userList OR room_id=$roomId"
  $ownedSeatPredicate = "seat_id IN (SELECT id FROM seat_catalog WHERE room_id=$roomId AND id IN $seatList)"
  $ownedReservationPredicate = "username IN $userList OR $ownedSeatPredicate"
  $ownedOrdersSubquery = "(SELECT id FROM repair_order WHERE $ownedOrderPredicate)"
  $ownedApplicationsSubquery = "(SELECT id FROM room_application WHERE $ownedApplicationPredicate)"

  $summary = [ordered]@{
    runId = [string]$plan.runId
    repairOrders = @($records.repairOrders | ForEach-Object { [string]$_.id })
    roomApplications = @($records.roomApplications | ForEach-Object { [string]$_.id })
    reservations = @($records.reservations | ForEach-Object { [string]$_.id })
    retainedAudit = $true
  } | ConvertTo-Json -Compress -Depth 5

  return @"
BEGIN;
SET LOCAL lock_timeout = '10000';
SET LOCAL statement_timeout = '45000';
SELECT pg_advisory_xact_lock(hashtext('campus_smoke:m3-e2e-fixture'));
DO `$business`$
DECLARE
  n bigint;
  total bigint;
BEGIN
  IF current_database() <> $(ConvertTo-CampusFixtureSqlLiteral $Context.Target.DatabaseName) THEN
    RAISE EXCEPTION 'unsafe business database';
  END IF;
  IF COALESCE(host(inet_server_addr()),'') <> '127.0.0.1' OR COALESCE(inet_server_port(),0) <> $([int]$Context.Target.Port) THEN
    RAISE EXCEPTION 'unsafe business database endpoint';
  END IF;
  IF current_user <> $expectedUserSql THEN
    RAISE EXCEPTION 'unsafe business database user';
  END IF;
  IF (SELECT count(*) FROM pg_stat_activity WHERE datname=current_database() AND pid<>pg_backend_pid()) <> 0 THEN
    RAISE EXCEPTION 'database sessions still active';
  END IF;
  IF NOT EXISTS(SELECT 1 FROM audit_event WHERE resource_type=$auditType AND resource_id=$runId AND action='PREPARED') THEN
    RAISE EXCEPTION 'fixture ownership audit missing';
  END IF;
  IF EXISTS(SELECT 1 FROM audit_event WHERE resource_type=$auditType AND resource_id=$runId AND action='BUSINESS_FINALIZED') THEN
    RAISE EXCEPTION 'business fixture already finalized';
  END IF;
  IF EXISTS(SELECT 1 FROM repair_order WHERE room_id=$roomId AND (reporter NOT IN $userList OR (technician IS NOT NULL AND technician NOT IN $userList)))
     OR EXISTS(SELECT 1 FROM repair_order WHERE (reporter IN $userList OR COALESCE(technician,'') IN $userList) AND room_id<>$roomId)
     OR EXISTS(SELECT 1 FROM repair_step WHERE order_id IN $ownedOrdersSubquery AND actor NOT IN $userList AND actor <> 'system')
     OR EXISTS(SELECT 1 FROM repair_step WHERE order_id NOT IN $ownedOrdersSubquery AND actor IN $userList)
     OR EXISTS(SELECT 1 FROM room_application WHERE room_id=$roomId AND applicant NOT IN $userList)
     OR EXISTS(SELECT 1 FROM room_application WHERE applicant IN $userList AND room_id<>$roomId)
     OR EXISTS(SELECT 1 FROM room_application_step WHERE application_id IN $ownedApplicationsSubquery AND actor NOT IN $userList AND actor <> 'system')
     OR EXISTS(SELECT 1 FROM room_application_step WHERE application_id NOT IN $ownedApplicationsSubquery AND actor IN $userList)
     OR EXISTS(SELECT 1 FROM seat_reservation WHERE $ownedSeatPredicate AND username NOT IN $userList)
     OR EXISTS(SELECT 1 FROM seat_reservation WHERE username IN $userList AND NOT ($ownedSeatPredicate))
     OR EXISTS(SELECT 1 FROM seat_repair_affected_application WHERE (ticket_id IN $ownedOrdersSubquery AND application_id NOT IN $ownedApplicationsSubquery) OR (application_id IN $ownedApplicationsSubquery AND ticket_id NOT IN $ownedOrdersSubquery)) THEN
    RAISE EXCEPTION 'foreign business data references fixture resources';
  END IF;
  SELECT count(*) INTO n FROM repair_order WHERE id IN $orderUuid;
  SELECT count(*) INTO total FROM repair_order WHERE $ownedOrderPredicate;
  IF n <> $($orderIds.Count) OR total <> $($orderIds.Count) THEN RAISE EXCEPTION 'repair order inventory changed'; END IF;
  SELECT count(*) INTO n FROM repair_step WHERE seq IN $repairStepBigint;
  SELECT count(*) INTO total FROM repair_step WHERE order_id IN $ownedOrdersSubquery;
  IF n <> $($repairStepIds.Count) OR total <> $($repairStepIds.Count) THEN RAISE EXCEPTION 'repair step inventory changed'; END IF;
  SELECT count(*) INTO n FROM repair_command WHERE $commandWhere;
  SELECT count(*) INTO total FROM repair_command WHERE order_id IN $ownedOrdersSubquery;
  IF n <> $($repairCommands.Count) OR total <> $($repairCommands.Count) THEN RAISE EXCEPTION 'repair command inventory changed'; END IF;
  SELECT count(*) INTO n FROM repair_escalation WHERE $escalationWhere;
  SELECT count(*) INTO total FROM repair_escalation WHERE order_id IN $ownedOrdersSubquery;
  IF n <> $($repairEscalations.Count) OR total <> $($repairEscalations.Count) THEN RAISE EXCEPTION 'repair escalation inventory changed'; END IF;
  SELECT count(*) INTO n FROM room_application WHERE id IN $applicationUuid;
  SELECT count(*) INTO total FROM room_application WHERE $ownedApplicationPredicate;
  IF n <> $($applicationIds.Count) OR total <> $($applicationIds.Count) THEN RAISE EXCEPTION 'application inventory changed'; END IF;
  SELECT count(*) INTO n FROM room_application_step WHERE seq IN $applicationStepBigint;
  SELECT count(*) INTO total FROM room_application_step WHERE application_id IN $ownedApplicationsSubquery;
  IF n <> $($applicationStepIds.Count) OR total <> $($applicationStepIds.Count) THEN RAISE EXCEPTION 'application step inventory changed'; END IF;
  SELECT count(*) INTO n FROM seat_reservation WHERE id IN $reservationUuid;
  SELECT count(*) INTO total FROM seat_reservation WHERE $ownedReservationPredicate;
  IF n <> $($reservationIds.Count) OR total <> $($reservationIds.Count) THEN RAISE EXCEPTION 'reservation inventory changed'; END IF;
  SELECT count(*) INTO n FROM seat_room_hold WHERE application_id IN $holdApplicationUuid;
  SELECT count(*) INTO total FROM seat_room_hold WHERE room_id=$roomId OR application_id IN $ownedApplicationsSubquery;
  IF n <> $($holdApplicationIds.Count) OR total <> $($holdApplicationIds.Count) THEN RAISE EXCEPTION 'room hold inventory changed'; END IF;
  SELECT count(*) INTO n FROM seat_repair_block WHERE ticket_id IN $blockUuid;
  SELECT count(*) INTO total FROM seat_repair_block WHERE room_id=$roomId OR ticket_id IN $ownedOrdersSubquery;
  IF n <> $($blockIds.Count) OR total <> $($blockIds.Count) THEN RAISE EXCEPTION 'repair block inventory changed'; END IF;
  SELECT count(*) INTO n FROM seat_repair_affected_application WHERE $affectedWhere;
  SELECT count(*) INTO total FROM seat_repair_affected_application WHERE ticket_id IN $ownedOrdersSubquery OR application_id IN $ownedApplicationsSubquery;
  IF n <> $($affectedApps.Count) OR total <> $($affectedApps.Count) THEN RAISE EXCEPTION 'affected application inventory changed'; END IF;
  SELECT count(*) INTO n FROM seat_hold_attempt WHERE attempt_id IN $attemptUuid;
  SELECT count(*) INTO total FROM seat_hold_attempt WHERE room_id=$roomId OR application_id IN $ownedApplicationsSubquery;
  IF n <> $($attemptIds.Count) OR total <> $($attemptIds.Count) THEN RAISE EXCEPTION 'hold attempt inventory changed'; END IF;
  SELECT count(*) INTO n FROM seat_cancelled_source WHERE $cancelledWhere;
  SELECT count(*) INTO total FROM seat_cancelled_source WHERE room_id=$roomId OR (kind='APPLICATION' AND source_id IN $ownedApplicationsSubquery) OR (kind='REPAIR' AND source_id IN $ownedOrdersSubquery);
  IF n <> $($cancelled.Count) OR total <> $($cancelled.Count) THEN RAISE EXCEPTION 'cancelled source inventory changed'; END IF;
  SELECT count(*) INTO n FROM notification_outbox WHERE id IN $notificationBigint;
  SELECT count(*) INTO total FROM notification_outbox
    WHERE username IN $userList
       OR EXISTS (SELECT 1 FROM repair_order ro WHERE ro.id IN $ownedOrdersSubquery AND (business_key LIKE 'repair:' || ro.id::text || ':%' OR business_key LIKE 'M3:' || ro.id::text || ':%'))
       OR EXISTS (SELECT 1 FROM room_application ra WHERE ra.id IN $ownedApplicationsSubquery AND business_key LIKE 'room-app:' || ra.id::text || ':%');
  IF n <> $($notificationIds.Count) OR total <> $($notificationIds.Count) THEN RAISE EXCEPTION 'notification inventory changed'; END IF;
END
`$business`$;
DELETE FROM notification_outbox WHERE id IN $notificationBigint;
DELETE FROM spring_session_attributes
WHERE session_primary_id IN (SELECT primary_id FROM spring_session WHERE principal_name IN $userList);
DELETE FROM spring_session WHERE principal_name IN $userList;
DELETE FROM repair_command WHERE $commandWhere;
DELETE FROM repair_escalation WHERE $escalationWhere;
DELETE FROM repair_step WHERE seq IN $repairStepBigint;
DELETE FROM room_application_step WHERE seq IN $applicationStepBigint;
DELETE FROM seat_room_hold WHERE application_id IN $holdApplicationUuid;
DELETE FROM seat_hold_attempt WHERE attempt_id IN $attemptUuid;
DELETE FROM seat_cancelled_source WHERE $cancelledWhere;
DELETE FROM seat_repair_affected_application WHERE $affectedWhere;
DELETE FROM seat_reservation WHERE id IN $reservationUuid;
DELETE FROM seat_repair_block WHERE ticket_id IN $blockUuid;
DELETE FROM room_application WHERE id IN $applicationUuid;
DELETE FROM repair_order WHERE id IN $orderUuid;
DELETE FROM notification_contact WHERE username IN $userList;
DELETE FROM seat_room_manager WHERE room_id=$roomId;
DELETE FROM access_grant WHERE username IN $userList;
DELETE FROM seat_room_code WHERE room_id=$roomId;
DELETE FROM seat_catalog WHERE room_id=$roomId AND id IN $seatList;
DELETE FROM seat_room WHERE id=$roomId;
DELETE FROM seat_building WHERE name=$building;
DELETE FROM identity_account WHERE username IN $userList;
DO `$business`$
BEGIN
  IF EXISTS(SELECT 1 FROM identity_account WHERE username IN $userList)
     OR EXISTS(SELECT 1 FROM access_grant WHERE username IN $userList)
     OR EXISTS(SELECT 1 FROM spring_session WHERE principal_name IN $userList)
     OR EXISTS(SELECT 1 FROM seat_catalog WHERE room_id=$roomId)
     OR EXISTS(SELECT 1 FROM seat_room WHERE id=$roomId)
     OR EXISTS(SELECT 1 FROM seat_building WHERE name=$building)
     OR EXISTS(SELECT 1 FROM repair_order WHERE id IN $orderUuid)
     OR EXISTS(SELECT 1 FROM repair_step WHERE seq IN $repairStepBigint)
     OR EXISTS(SELECT 1 FROM repair_command WHERE $commandWhere)
     OR EXISTS(SELECT 1 FROM repair_escalation WHERE $escalationWhere)
     OR EXISTS(SELECT 1 FROM room_application WHERE id IN $applicationUuid)
     OR EXISTS(SELECT 1 FROM room_application_step WHERE seq IN $applicationStepBigint)
     OR EXISTS(SELECT 1 FROM seat_reservation WHERE id IN $reservationUuid)
     OR EXISTS(SELECT 1 FROM seat_room_hold WHERE application_id IN $holdApplicationUuid)
     OR EXISTS(SELECT 1 FROM seat_repair_block WHERE ticket_id IN $blockUuid)
     OR EXISTS(SELECT 1 FROM seat_repair_affected_application WHERE $affectedWhere)
     OR EXISTS(SELECT 1 FROM seat_hold_attempt WHERE attempt_id IN $attemptUuid)
     OR EXISTS(SELECT 1 FROM seat_cancelled_source WHERE $cancelledWhere)
     OR EXISTS(SELECT 1 FROM notification_outbox WHERE id IN $notificationBigint) THEN
    RAISE EXCEPTION 'business fixture cleanup incomplete';
  END IF;
END
`$business`$;
INSERT INTO audit_event(actor,action,resource_type,resource_id,detail)
VALUES ('m3-e2e-business-fixture','BUSINESS_FINALIZED',$auditType,$runId,`$detail`$$summary`$detail`$);
COMMIT;
SELECT 'FINALIZED';
"@
}

function Invoke-CampusBusinessFinalize {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Root,
    [Parameter(Mandatory = $true)]
    [string]$StatePath,
    [switch]$AllowDatabaseWrites,
    [switch]$AllowBusinessDataDeletion,
    [scriptblock]$ProcessStateProbe,
    [scriptblock]$ProcessExecutor
  )

  Assert-DatabaseWriteAuthorization -AllowDatabaseWrites:$AllowDatabaseWrites
  if (-not $AllowBusinessDataDeletion) {
    throw "Business data deletion requires -AllowBusinessDataDeletion."
  }
  $context = Get-CampusBusinessContext -Root $Root -StatePath $StatePath
  Assert-CampusBusinessServicesStopped -Context $context -ProcessStateProbe $ProcessStateProbe
  $manifest = Read-CampusBusinessManifest -Path $context.BusinessManifestPath -Plan $context.Plan
  $runLock = $null
  $databaseLock = $null
  try {
    $runLock = Enter-CampusRunLock -Root $context.Root
    $databaseLock = Enter-CampusFixtureDatabaseLock -TargetDatabase $context.Target
    [void](Assert-CampusBusinessDatabaseIdentity -Context $context -ProcessExecutor $ProcessExecutor)
    $inventory = Read-CampusBusinessInventory -Context $context -ProcessExecutor $ProcessExecutor
    $normalized = ConvertTo-CampusBusinessInventoryRecords -Inventory $inventory
    $allRecordsEmpty = @($normalized.Records.repairOrders).Count -eq 0 -and
      @($normalized.Records.repairSteps).Count -eq 0 -and
      @($normalized.Records.repairCommands).Count -eq 0 -and
      @($normalized.Records.repairEscalations).Count -eq 0 -and
      @($normalized.Records.roomApplications).Count -eq 0 -and
      @($normalized.Records.applicationSteps).Count -eq 0 -and
      @($normalized.Records.reservations).Count -eq 0 -and
      @($normalized.Records.roomHolds).Count -eq 0 -and
      @($normalized.Records.repairBlocks).Count -eq 0 -and
      @($normalized.Records.affectedApplications).Count -eq 0 -and
      @($normalized.Records.holdAttempts).Count -eq 0 -and
      @($normalized.Records.cancelledSources).Count -eq 0 -and
      @($normalized.Records.notifications).Count -eq 0
    if ([int]$normalized.FinalizedAuditCount -eq 1 -and $allRecordsEmpty) {
      Remove-Item -LiteralPath $context.BusinessManifestPath -Force
      Remove-Item -LiteralPath $context.ObservationsPath -Force -ErrorAction SilentlyContinue
      Remove-Item -LiteralPath $context.FixtureManifestPath -Force
      return [pscustomobject]@{
        finalized = $true
        alreadyFinalized = $true
        runId = [string]$context.Plan.runId
        retainedAudit = $true
      }
    }
    if (-not (Test-CampusBusinessInventoryMatchesManifest -Manifest $manifest -Inventory $inventory)) {
      throw "Business inventory changed. Refresh the business manifest."
    }
    if (-not $manifest.cleanupEligible -or @($normalized.ForeignReferences).Count -gt 0) {
      throw "Foreign business data references this run. Cleanup is not safe."
    }
    $finalizing = New-CampusBusinessManifest -Plan $context.Plan `
      -InventoryRecords $normalized -ForeignReferences $normalized.ForeignReferences `
      -Observations @($manifest.observations) -Lifecycle "FINALIZING"
    Write-CampusBusinessManifest -Path $context.BusinessManifestPath -Manifest $finalizing `
      -Plan $context.Plan
    $result = Invoke-CampusFixturePsql -Purpose "BusinessFinalize" -Context $context `
      -Sql (Get-CampusBusinessFinalizeSql -Context $context -Manifest $finalizing) `
      -TimeoutSeconds 60 -ProcessExecutor $ProcessExecutor
    if ($null -eq $result -or $result.ExitCode -ne 0 -or
        ([string]$result.StdOut).Trim() -cne "FINALIZED") {
      throw "Business data finalization failed. Recovery evidence was preserved."
    }
    Remove-Item -LiteralPath $context.BusinessManifestPath -Force
    Remove-Item -LiteralPath $context.ObservationsPath -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $context.FixtureManifestPath -Force
    return [pscustomobject]@{
      finalized = $true
      alreadyFinalized = $false
      runId = [string]$context.Plan.runId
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

function Invoke-CampusBusinessRecovery {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Root,
    [Parameter(Mandatory = $true)]
    [string]$StatePath,
    [scriptblock]$ProcessExecutor
  )
  $context = Get-CampusBusinessContext -Root $Root -StatePath $StatePath
  $manifest = Read-CampusBusinessManifest -Path $context.BusinessManifestPath -Plan $context.Plan
  $runLock = $null
  $databaseLock = $null
  try {
    $runLock = Enter-CampusRunLock -Root $context.Root
    $databaseLock = Enter-CampusFixtureDatabaseLock -TargetDatabase $context.Target
    [void](Assert-CampusBusinessDatabaseIdentity -Context $context -ProcessExecutor $ProcessExecutor)
    $inventory = Read-CampusBusinessInventory -Context $context -ProcessExecutor $ProcessExecutor
    $normalized = ConvertTo-CampusBusinessInventoryRecords -Inventory $inventory
    $allRecordsEmpty = @($normalized.Records.repairOrders).Count -eq 0 -and
      @($normalized.Records.repairSteps).Count -eq 0 -and
      @($normalized.Records.repairCommands).Count -eq 0 -and
      @($normalized.Records.repairEscalations).Count -eq 0 -and
      @($normalized.Records.roomApplications).Count -eq 0 -and
      @($normalized.Records.applicationSteps).Count -eq 0 -and
      @($normalized.Records.reservations).Count -eq 0 -and
      @($normalized.Records.roomHolds).Count -eq 0 -and
      @($normalized.Records.repairBlocks).Count -eq 0 -and
      @($normalized.Records.affectedApplications).Count -eq 0 -and
      @($normalized.Records.holdAttempts).Count -eq 0 -and
      @($normalized.Records.cancelledSources).Count -eq 0 -and
      @($normalized.Records.notifications).Count -eq 0
    $matches = Test-CampusBusinessInventoryMatchesManifest -Manifest $manifest -Inventory $inventory
    return [pscustomobject]@{
      recoverable = ($matches -and $manifest.cleanupEligible)
      finalized = ([int]$normalized.FinalizedAuditCount -eq 1 -and $allRecordsEmpty)
      runId = [string]$context.Plan.runId
      manifestPath = $context.BusinessManifestPath
      cleanupEligible = [bool]$manifest.cleanupEligible
      statePresent = (Test-Path -LiteralPath $context.StatePath -PathType Leaf)
      inventoryMatches = $matches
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
