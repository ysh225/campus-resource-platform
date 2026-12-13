$ErrorActionPreference = "Stop"

$script:CampusFixtureSchemaVersion = 1
$script:CampusFixtureOwner = "verify-campus-resource-platform-fixture"
$script:CampusFixtureAuditResourceType = "M3_E2E_FIXTURE"

function Get-CampusFixtureManifestPath {
  param(
    [Parameter(Mandatory = $true)]
    [string]$StatePath
  )
  return [IO.Path]::GetFullPath($StatePath) + ".fixture.json"
}

function New-CampusFixturePlan {
  param(
    [Parameter(Mandatory = $true)]
    [string]$RunId,
    [Parameter(Mandatory = $true)]
    [string]$Root,
    [Parameter(Mandatory = $true)]
    $TargetDatabase
  )

  $parsedRunId = [guid]::Empty
  if (-not [guid]::TryParse($RunId, [ref]$parsedRunId) -or
      $RunId -cne $parsedRunId.ToString("N")) {
    throw "Invalid fixture run identifier."
  }
  $target = Resolve-SafeTestJdbcUrl -JdbcUrl (
    "jdbc:postgresql://$($TargetDatabase.Host):$($TargetDatabase.Port)/$($TargetDatabase.DatabaseName)"
  )
  $normalizedRunId = $parsedRunId.ToString("N")
  $token = $normalizedRunId.Substring(0, 16)
  $roomId = "m3e2e-$token"
  $seatIds = @(
    "$roomId-a01",
    "$roomId-a02"
  )
  $accounts = @(
    [ordered]@{
      role = "reporterA"
      username = "e2e_${token}_reporter_a"
      accountRole = "STUDENT"
      permissions = @("SEAT_BOOK", "ROOM_APPLY")
      seed = "student1"
    },
    [ordered]@{
      role = "reporterB"
      username = "e2e_${token}_reporter_b"
      accountRole = "STUDENT"
      permissions = @("SEAT_BOOK", "ROOM_APPLY")
      seed = "student1"
    },
    [ordered]@{
      role = "dispatcher"
      username = "e2e_${token}_dispatcher"
      accountRole = "STAFF"
      permissions = @("REPAIR_DISPATCH")
      seed = "dispatcher"
    },
    [ordered]@{
      role = "technicianA"
      username = "e2e_${token}_tech_a"
      accountRole = "STAFF"
      permissions = @("REPAIR_WORK")
      seed = "tech1"
    },
    [ordered]@{
      role = "technicianB"
      username = "e2e_${token}_tech_b"
      accountRole = "STAFF"
      permissions = @("REPAIR_WORK")
      seed = "tech2"
    },
    [ordered]@{
      role = "admin"
      username = "e2e_${token}_admin"
      accountRole = "STAFF"
      permissions = @("AUTH_MANAGE", "ROOM_MANAGE", "SETTINGS_MANAGE", "AUDIT_READ")
      seed = "sysadmin"
    },
    [ordered]@{
      role = "deptReviewer"
      username = "e2e_${token}_dept_reviewer"
      accountRole = "STAFF"
      permissions = @("DEPT_APPROVE")
      seed = "deptreview"
    },
    [ordered]@{
      role = "venueReviewer"
      username = "e2e_${token}_venue_reviewer"
      accountRole = "STAFF"
      permissions = @("VENUE_APPROVE")
      seed = "venuereview"
    }
  )
  return [ordered]@{
    runId = $normalizedRunId
    token = $token
    repoRoot = Get-NormalizedCampusRoot -Root $Root
    targetDatabase = [ordered]@{
      host = $target.Host
      port = $target.Port
      databaseName = $target.DatabaseName
    }
    ownershipToken = "fixture-$token"
    building = "M3 E2E Fixture $token"
    room = [ordered]@{
      id = $roomId
      name = "M3 E2E Room $token"
      department = "CS"
      floor = 80
      roomNumber = "E2E-$($token.Substring(0, 8))"
      seatIds = $seatIds
    }
    accounts = $accounts
  }
}

function New-CampusFixtureManifest {
  param(
    [Parameter(Mandatory = $true)]
    $Plan,
    [ValidateSet("PREPARING", "READY", "FINALIZING", "FAILED")]
    [string]$Lifecycle = "PREPARING",
    [bool]$Succeeded = $false,
    [string]$Failure = ""
  )

  if ($Failure.Length -gt 240 -or $Failure.Contains("`r") -or $Failure.Contains("`n")) {
    throw "Invalid fixture failure detail."
  }
  return [ordered]@{
    schemaVersion = $script:CampusFixtureSchemaVersion
    owner = $script:CampusFixtureOwner
    runId = [string]$Plan.runId
    repoRoot = [string]$Plan.repoRoot
    createdAtUtc = [DateTime]::UtcNow.ToString("o")
    lifecycle = $Lifecycle
    targetDatabase = [ordered]@{
      host = [string]$Plan.targetDatabase.host
      port = [int]$Plan.targetDatabase.port
      databaseName = [string]$Plan.targetDatabase.databaseName
    }
    ownership = [ordered]@{
      token = [string]$Plan.ownershipToken
      building = [string]$Plan.building
      roomId = [string]$Plan.room.id
      seatIds = @($Plan.room.seatIds)
      usernames = @($Plan.accounts | ForEach-Object { [string]$_.username })
    }
    accounts = @(
      $Plan.accounts | ForEach-Object {
        [ordered]@{
          role = [string]$_.role
          username = [string]$_.username
          accountRole = [string]$_.accountRole
          permissions = @($_.permissions)
        }
      }
    )
    room = [ordered]@{
      id = [string]$Plan.room.id
      name = [string]$Plan.room.name
      department = [string]$Plan.room.department
      building = [string]$Plan.building
      floor = [int]$Plan.room.floor
      roomNumber = [string]$Plan.room.roomNumber
      seatIds = @($Plan.room.seatIds)
    }
    auditResourceType = $script:CampusFixtureAuditResourceType
    succeeded = $Succeeded
    failure = $Failure
  }
}

function Assert-CampusFixtureManifest {
  param(
    [Parameter(Mandatory = $true)]
    $Manifest,
    [string]$ExpectedRunId,
    [string]$ExpectedRepoRoot,
    [string[]]$AllowedLifecycles = @("PREPARING", "READY", "FINALIZING", "FAILED")
  )

  $names = @(Get-CampusObjectPropertyNames -Value $Manifest)
  $expectedNames = @(
    "schemaVersion", "owner", "runId", "repoRoot", "createdAtUtc", "lifecycle",
    "targetDatabase", "ownership", "accounts", "room", "auditResourceType",
    "succeeded", "failure"
  )
  if ($names.Count -ne $expectedNames.Count -or
      @($expectedNames | Where-Object { $names -cnotcontains $_ }).Count -gt 0) {
    throw "Invalid fixture manifest."
  }
  if (($Manifest.schemaVersion -isnot [int] -and $Manifest.schemaVersion -isnot [long]) -or
      [int]$Manifest.schemaVersion -ne $script:CampusFixtureSchemaVersion -or
      [string]$Manifest.owner -cne $script:CampusFixtureOwner -or
      [string]$Manifest.auditResourceType -cne $script:CampusFixtureAuditResourceType) {
    throw "Unsupported fixture manifest schema."
  }
  $parsedRunId = [guid]::Empty
  if (-not [guid]::TryParse([string]$Manifest.runId, [ref]$parsedRunId) -or
      [string]$Manifest.runId -cne $parsedRunId.ToString("N")) {
    throw "Invalid fixture manifest run identifier."
  }
  if (-not [string]::IsNullOrWhiteSpace($ExpectedRunId) -and
      [string]$Manifest.runId -cne $ExpectedRunId) {
    throw "Fixture manifest belongs to another run."
  }
  $repoRoot = Get-NormalizedCampusRoot -Root ([string]$Manifest.repoRoot)
  if (-not [string]::IsNullOrWhiteSpace($ExpectedRepoRoot) -and
      $repoRoot -ine (Get-NormalizedCampusRoot -Root $ExpectedRepoRoot)) {
    throw "Fixture manifest belongs to another repository worktree."
  }
  [void](Assert-CampusTimestamp -Value ([string]$Manifest.createdAtUtc))
  if ($AllowedLifecycles -cnotcontains [string]$Manifest.lifecycle) {
    throw "Fixture manifest lifecycle is not acceptable for this operation."
  }
  if ($Manifest.succeeded -isnot [bool] -or
      ($Manifest.succeeded -and -not [string]::IsNullOrWhiteSpace([string]$Manifest.failure)) -or
      ([string]$Manifest.lifecycle -ceq "FAILED" -and
        [string]::IsNullOrWhiteSpace([string]$Manifest.failure))) {
    throw "Invalid fixture manifest result."
  }
  if ([string]$Manifest.failure -match "[\r\n]" -or ([string]$Manifest.failure).Length -gt 240) {
    throw "Invalid fixture manifest result."
  }

  $plan = New-CampusFixturePlan -RunId $parsedRunId.ToString("N") `
    -Root $repoRoot -TargetDatabase $Manifest.targetDatabase
  $targetNames = @(Get-CampusObjectPropertyNames -Value $Manifest.targetDatabase)
  if (($targetNames -join "`n") -cne (@("host", "port", "databaseName") -join "`n") -or
      [string]$Manifest.targetDatabase.host -cne [string]$plan.targetDatabase.host -or
      [int]$Manifest.targetDatabase.port -ne [int]$plan.targetDatabase.port -or
      [string]$Manifest.targetDatabase.databaseName -cne [string]$plan.targetDatabase.databaseName) {
    throw "Invalid fixture target database."
  }
  $ownershipNames = @(Get-CampusObjectPropertyNames -Value $Manifest.ownership)
  $expectedOwnershipNames = @("token", "building", "roomId", "seatIds", "usernames")
  if (($ownershipNames -join "`n") -cne ($expectedOwnershipNames -join "`n") -or
      [string]$Manifest.ownership.token -cne [string]$plan.ownershipToken -or
      [string]$Manifest.ownership.building -cne [string]$plan.building -or
      [string]$Manifest.ownership.roomId -cne [string]$plan.room.id -or
      (@($Manifest.ownership.seatIds) -join "`n") -cne (@($plan.room.seatIds) -join "`n") -or
      (@($Manifest.ownership.usernames) -join "`n") -cne
        (@($plan.accounts | ForEach-Object { [string]$_.username }) -join "`n")) {
    throw "Fixture ownership record does not match this run."
  }
  if (@($Manifest.accounts).Count -ne $plan.accounts.Count) {
    throw "Invalid fixture account inventory."
  }
  for ($index = 0; $index -lt $plan.accounts.Count; $index++) {
    $actual = $Manifest.accounts[$index]
    $expected = $plan.accounts[$index]
    $accountNames = @(Get-CampusObjectPropertyNames -Value $actual)
    if (($accountNames -join "`n") -cne (@("role", "username", "accountRole", "permissions") -join "`n") -or
        [string]$actual.role -cne [string]$expected.role -or
        [string]$actual.username -cne [string]$expected.username -or
        [string]$actual.accountRole -cne [string]$expected.accountRole -or
        (@($actual.permissions) -join "`n") -cne (@($expected.permissions) -join "`n")) {
      throw "Invalid fixture account inventory."
    }
  }
  $roomNames = @(Get-CampusObjectPropertyNames -Value $Manifest.room)
  $expectedRoomNames = @("id", "name", "department", "building", "floor", "roomNumber", "seatIds")
  if (($roomNames -join "`n") -cne ($expectedRoomNames -join "`n") -or
      [string]$Manifest.room.id -cne [string]$plan.room.id -or
      [string]$Manifest.room.name -cne [string]$plan.room.name -or
      [string]$Manifest.room.department -cne [string]$plan.room.department -or
      [string]$Manifest.room.building -cne [string]$plan.building -or
      [int]$Manifest.room.floor -ne [int]$plan.room.floor -or
      [string]$Manifest.room.roomNumber -cne [string]$plan.room.roomNumber -or
      (@($Manifest.room.seatIds) -join "`n") -cne (@($plan.room.seatIds) -join "`n")) {
    throw "Invalid fixture room inventory."
  }
  return $Manifest
}

function Read-CampusFixtureManifest {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path,
    [string]$ExpectedRunId,
    [string]$ExpectedRepoRoot,
    [string[]]$AllowedLifecycles = @("PREPARING", "READY", "FINALIZING", "FAILED")
  )
  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
    throw "Fixture manifest is missing."
  }
  try {
    $item = Get-Item -LiteralPath $Path -ErrorAction Stop
    if ($item.Length -le 0 -or $item.Length -gt 262144) {
      throw "Invalid fixture manifest."
    }
    $manifest = Get-Content -Raw -Encoding utf8 $Path | ConvertFrom-Json -ErrorAction Stop
    return Assert-CampusFixtureManifest -Manifest $manifest `
      -ExpectedRunId $ExpectedRunId -ExpectedRepoRoot $ExpectedRepoRoot `
      -AllowedLifecycles $AllowedLifecycles
  } catch {
    throw "Invalid or untrusted fixture manifest."
  }
}

function Write-CampusFixtureManifest {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path,
    [Parameter(Mandatory = $true)]
    $Manifest
  )
  [void](Assert-CampusFixtureManifest -Manifest $Manifest `
    -ExpectedRunId ([string]$Manifest.runId) `
    -ExpectedRepoRoot ([string]$Manifest.repoRoot))
  Write-CampusAtomicJson -Path $Path -Value $Manifest
}

function Enter-CampusFixtureDatabaseLock {
  param(
    [Parameter(Mandatory = $true)]
    $TargetDatabase,
    [int]$TimeoutMilliseconds = 0
  )
  $target = Resolve-SafeTestJdbcUrl -JdbcUrl (
    "jdbc:postgresql://$($TargetDatabase.Host):$($TargetDatabase.Port)/$($TargetDatabase.DatabaseName)"
  )
  $key = "$($target.Host):$($target.Port)/$($target.DatabaseName)"
  $sha = [Security.Cryptography.SHA256]::Create()
  try {
    $hash = (($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($key.ToLowerInvariant())) |
      ForEach-Object { $_.ToString("x2") }) -join "").Substring(0, 20)
  } finally {
    $sha.Dispose()
  }
  $mutex = New-Object Threading.Mutex($false, "Local\CampusFixtureDb_$hash")
  $acquired = $false
  try {
    $acquired = $mutex.WaitOne($TimeoutMilliseconds, $false)
  } catch [Threading.AbandonedMutexException] {
    $acquired = $true
  } catch {
    $mutex.Dispose()
    throw "Unable to acquire the shared fixture database lock."
  }
  if (-not $acquired) {
    $mutex.Dispose()
    throw "Another fixture operation is using the shared test database."
  }
  return [pscustomobject]@{
    Mutex = $mutex
    DatabaseKey = $key
  }
}

function Exit-CampusFixtureDatabaseLock {
  param(
    [Parameter(Mandatory = $true)]
    $Lock
  )
  if ($null -eq $Lock -or $null -eq $Lock.Mutex) {
    return
  }
  try {
    $Lock.Mutex.ReleaseMutex()
  } finally {
    $Lock.Mutex.Dispose()
  }
}
