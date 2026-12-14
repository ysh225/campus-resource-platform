$ErrorActionPreference = "Stop"
. (Join-Path (Split-Path -Parent $PSScriptRoot) "business-fixtures.ps1")

$script:passed = 0
function Pass([string]$id) {
  $script:passed++
  Write-Output "PASS $id"
}

function Assert-Equal($actual, $expected, [string]$id) {
  if ($actual -ne $expected) {
    throw "$id failed"
  }
}

function Expect-FixedFailure([scriptblock]$action, [string]$expected, [string]$id) {
  $rejected = $false
  try {
    & $action | Out-Null
  } catch {
    $rejected = $true
    if ($_.Exception.Message -cne $expected) {
      throw "$id returned an unsafe error: $($_.Exception.Message)"
    }
  }
  if (-not $rejected) {
    throw "$id expected failure"
  }
  Pass $id
}

function Result([int]$exitCode, [string]$stdout = "", [string]$stderr = "") {
  return [pscustomobject]@{
    ProcessId = 1
    ExitCode = $exitCode
    StdOut = $stdout
    StdErr = $stderr
  }
}

function InventoryJson([string]$runId, [string]$roomId, [bool]$foreign = $false) {
  $repairJson = if ($foreign) { "[]" } else { "[" + ([ordered]@{
    id = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
    reference = "BX-900001"
    status = "CLOSED"
    reporter = "e2e_${runId}_reporter_a"
    technician = "e2e_${runId}_tech_a"
    roomId = $roomId
  } | ConvertTo-Json -Compress) + "]" }
  $foreignJson = if ($foreign) {
    "[" + ([ordered]@{
      type = "seat_reservation"
      id = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
      reason = "foreign reservation"
    } | ConvertTo-Json -Compress) + "]"
  } else { "[]" }
  $commandJson = "[" + ([ordered]@{
    orderId = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
    operation = "START"
    completed = $true
  } | ConvertTo-Json -Compress) + "]"
  $blockJson = "[" + ([ordered]@{
      ticketId = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
      roomId = $roomId
      released = $true
    } | ConvertTo-Json -Compress) + "]"
  $notificationJson = "[" + ([ordered]@{
      id = 7
      businessKey = "repair:aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa:step:11"
      status = "SENT"
    } | ConvertTo-Json -Compress) + "]"
  return '{"repairOrders":' + $repairJson +
    ',"repairSteps":[11,12]' +
    ',"repairCommands":' + $commandJson +
    ',"repairEscalations":[]' +
    ',"roomApplications":[]' +
    ',"applicationSteps":[]' +
    ',"reservations":[]' +
    ',"roomHolds":[]' +
    ',"repairBlocks":' + $blockJson +
    ',"affectedApplications":[]' +
    ',"holdAttempts":[]' +
    ',"cancelledSources":[]' +
    ',"notifications":' + $notificationJson +
    ',"foreignReferences":' + $foreignJson +
    ',"finalizedAuditCount":0}'
}

$testRoot = Join-Path ([IO.Path]::GetTempPath()) ("campus-business-fixture-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $testRoot | Out-Null
$oldPsql = $env:CAMPUS_PSQL
try {
  New-Item -ItemType Directory -Path (Join-Path $testRoot "frontend") -Force | Out-Null
  New-Item -ItemType Directory -Path (Join-Path $testRoot "backend") -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $testRoot "frontend/package.json"), "{}")
  [IO.File]::WriteAllText((Join-Path $testRoot "backend/pom.xml"), "<project/>")
  [IO.File]::WriteAllLines((Join-Path $testRoot ".env.local"), @(
    "CAMPUS_SMOKE_DB_URL=jdbc:postgresql://127.0.0.1:5432/campus_smoke",
    "CAMPUS_SMOKE_DB_USER=campus_smoke",
    "CAMPUS_SMOKE_DB_PASSWORD=SMOKE_PASSWORD_MARKER",
    "CAMPUS_DEMO_PASSWORD=DEMO_PASSWORD_MARKER"
  ), [Text.UTF8Encoding]::new($false))
  $fakePsql = Join-Path $testRoot "psql.exe"
  [IO.File]::WriteAllText($fakePsql, "")
  $env:CAMPUS_PSQL = $fakePsql

  $runId = "33333333333333333333333333333333"
  $target = [pscustomobject]@{
    Host = "127.0.0.1"
    Port = 5432
    DatabaseName = "campus_smoke"
  }
  $fixturePlan = New-CampusFixturePlan -RunId $runId -Root $testRoot -TargetDatabase $target
  $fixtureManifest = New-CampusFixtureManifest -Plan $fixturePlan -Lifecycle "READY" -Succeeded $true
  $statePath = Join-Path $testRoot "state.json"
  $fixtureManifestPath = Get-CampusFixtureManifestPath -StatePath $statePath
  Write-CampusFixtureManifest -Path $fixtureManifestPath -Manifest $fixtureManifest
  $businessPath = Get-CampusBusinessManifestPath -StatePath $statePath
  $observationsPath = Get-CampusBusinessObservationsPath -StatePath $statePath
  Assert-Equal $businessPath ($statePath + ".business.json") "B-PATH"
  Pass "B-PATH"

  Expect-FixedFailure {
    Assert-CampusStatePathAvailable -StatePath $statePath
  } "A fixture manifest exists and must be finalized or recovered before starting another run." `
    "B-NEW-RUN-BLOCKED-BY-FIXTURE"
  $fixtureHoldingPath = $fixtureManifestPath + ".holding"
  Move-Item -LiteralPath $fixtureManifestPath -Destination $fixtureHoldingPath
  [IO.File]::WriteAllText($businessPath, "{}", [Text.UTF8Encoding]::new($false))
  Expect-FixedFailure {
    Assert-CampusStatePathAvailable -StatePath $statePath
  } "A business cleanup record exists and must be finalized or recovered before starting another run." `
    "B-NEW-RUN-BLOCKED-BY-BUSINESS"
  Remove-Item -LiteralPath $businessPath -Force
  Move-Item -LiteralPath $fixtureHoldingPath -Destination $fixtureManifestPath

  [IO.File]::WriteAllText($observationsPath, (
    '{"kind":"repair","id":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","reference":"BX-900001","label":"ticket-one"}' +
    [Environment]::NewLine
  ), [Text.UTF8Encoding]::new($false))

  $script:calls = 0
  $executor = {
    param($spec)
    $script:calls++
    switch ([string]$spec.Purpose) {
      "Identity" { return Result 0 "campus_smoke|127.0.0.1|5432" }
      "BusinessInventory" { return Result 0 $script:inventoryJson }
      "BusinessFinalize" {
        if ($script:finalizeScenario -eq "fail") {
          return Result 1 "" "transaction rolled back"
        }
        return Result 0 "FINALIZED"
      }
      default { return Result 1 }
    }
  }

  $script:inventoryJson = InventoryJson $runId $fixturePlan.room.id
  $script:finalizeScenario = "ok"
  $inventory = Invoke-CampusBusinessInventory -Root $testRoot -StatePath $statePath `
    -ProcessExecutor $executor
  Assert-Equal $inventory.runId $runId "B-INVENTORY-RUN"
  if ($inventory.cleanupEligible -ne $true) {
    throw "B-INVENTORY-ELIGIBLE failed foreign=$(@($inventory.foreignReferences).Count)"
  }
  Pass "B-INVENTORY-ELIGIBLE"
  Assert-Equal @($inventory.records.repairOrders).Count 1 "B-INVENTORY-REPAIR"
  Assert-Equal @($inventory.observations).Count 1 "B-INVENTORY-OBSERVATION"
  Assert-Equal (Test-Path -LiteralPath $businessPath) $true "B-INVENTORY-MANIFEST"
  $manifestText = Get-Content -Raw -Encoding utf8 $businessPath
  if ($manifestText.Contains("SMOKE_PASSWORD_MARKER") -or $manifestText.Contains("DEMO_PASSWORD_MARKER")) {
    throw "B-INVENTORY-SECRET failed"
  }
  Pass "B-INVENTORY"
  Pass "B-INVENTORY-SECRET"

  $script:calls = 0
  Expect-FixedFailure {
    Invoke-CampusBusinessFinalize -Root $testRoot -StatePath $statePath -ProcessExecutor {
      param($spec)
      $script:calls++
      Result 0
    }
  } "Database writes are disabled. Pass -AllowDatabaseWrites only after explicit approval." "B-WRITE-GATE"
  Assert-Equal $script:calls 0 "B-WRITE-GATE-NO-IO"
  Pass "B-WRITE-GATE-NO-IO"

  $script:calls = 0
  Expect-FixedFailure {
    Invoke-CampusBusinessFinalize -Root $testRoot -StatePath $statePath `
      -AllowDatabaseWrites -ProcessExecutor {
        param($spec)
        $script:calls++
        Result 0
      }
  } "Business data deletion requires -AllowBusinessDataDeletion." "B-DELETE-GATE"
  Assert-Equal $script:calls 0 "B-DELETE-GATE-NO-IO"
  Pass "B-DELETE-GATE-NO-IO"

  $activeState = New-CampusRunState -Root $testRoot -TargetDatabase $target -RunId $runId
  Save-CampusRunState -StatePath $statePath -State $activeState -ExpectedRepoRoot $testRoot
  $script:calls = 0
  Expect-FixedFailure {
    Invoke-CampusBusinessFinalize -Root $testRoot -StatePath $statePath `
      -AllowDatabaseWrites -AllowBusinessDataDeletion -ProcessExecutor {
        param($spec)
        $script:calls++
        Result 0
      }
  } "Stop the verification services before business data cleanup." "B-STOP-SERVICES-FIRST"
  Assert-Equal $script:calls 0 "B-STOP-SERVICES-NO-IO"
  Pass "B-STOP-SERVICES-NO-IO"
  Remove-Item -LiteralPath $statePath -Force

  $script:calls = 0
  Expect-FixedFailure {
    Invoke-CampusBusinessFinalize -Root $testRoot -StatePath $statePath `
      -AllowDatabaseWrites -AllowBusinessDataDeletion -ProcessStateProbe { $false } `
      -ProcessExecutor {
        param($spec)
        $script:calls++
        Result 0
      }
  } "Verification ports must be free before business data cleanup." "B-PORTS"
  Assert-Equal $script:calls 0 "B-PORTS-NO-IO"
  Pass "B-PORTS-NO-IO"

  Remove-Item -LiteralPath $observationsPath -Force -ErrorAction SilentlyContinue
  $script:inventoryJson = InventoryJson $runId $fixturePlan.room.id $true
  $foreign = Invoke-CampusBusinessInventory -Root $testRoot -StatePath $statePath `
    -ProcessExecutor $executor
  Assert-Equal $foreign.cleanupEligible $false "B-FOREIGN-ELIGIBLE"
  Assert-Equal @($foreign.foreignReferences).Count 1 "B-FOREIGN-REFERENCE"
  Pass "B-FOREIGN-REFERENCE"

  $script:inventoryJson = InventoryJson $runId $fixturePlan.room.id
  [IO.File]::WriteAllText($observationsPath, (
    '{"kind":"repair","id":"cccccccc-cccc-4ccc-8ccc-cccccccccccc","reference":"BX-999999"}' +
    [Environment]::NewLine
  ), [Text.UTF8Encoding]::new($false))
  Expect-FixedFailure {
    Invoke-CampusBusinessInventory -Root $testRoot -StatePath $statePath `
      -ProcessExecutor $executor
  } "A recorded business observation is not owned by this run." "B-OBSERVATION-UNKNOWN"

  [IO.File]::WriteAllText($observationsPath, (
    '{"kind":"repair","id":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","reference":"BX-900001","label":"ticket-one"}' +
    [Environment]::NewLine
  ), [Text.UTF8Encoding]::new($false))
  $inventory = Invoke-CampusBusinessInventory -Root $testRoot -StatePath $statePath `
    -ProcessExecutor $executor
  [IO.File]::WriteAllText($businessPath, "{}", [Text.UTF8Encoding]::new($false))
  Expect-FixedFailure {
    Invoke-CampusBusinessFinalize -Root $testRoot -StatePath $statePath `
      -AllowDatabaseWrites -AllowBusinessDataDeletion -ProcessStateProbe { $true } `
      -ProcessExecutor $executor
  } "Invalid or untrusted business manifest." "B-CORRUPT-MANIFEST"

  Remove-Item -LiteralPath $businessPath -Force
  $inventory = Invoke-CampusBusinessInventory -Root $testRoot -StatePath $statePath `
    -ProcessExecutor $executor
  $recovery = Invoke-CampusBusinessRecovery -Root $testRoot -StatePath $statePath `
    -ProcessExecutor $executor
  Assert-Equal $recovery.recoverable $true "B-RECOVERY"
  Assert-Equal $recovery.runId $runId "B-RECOVERY-RUN"
  Pass "B-RECOVERY"

  $script:finalizeScenario = "fail"
  Expect-FixedFailure {
    Invoke-CampusBusinessFinalize -Root $testRoot -StatePath $statePath `
      -AllowDatabaseWrites -AllowBusinessDataDeletion -ProcessStateProbe { $true } `
      -ProcessExecutor $executor
  } "Business data finalization failed. Recovery evidence was preserved." "B-FINALIZE-FAILURE"
  Assert-Equal (Test-Path -LiteralPath $businessPath) $true "B-FINALIZE-FAILURE-MANIFEST"
  Pass "B-FINALIZE-FAILURE-MANIFEST"

  $script:finalizeScenario = "ok"
  $finalized = Invoke-CampusBusinessFinalize -Root $testRoot -StatePath $statePath `
    -AllowDatabaseWrites -AllowBusinessDataDeletion -ProcessStateProbe { $true } `
    -ProcessExecutor $executor
  Assert-Equal $finalized.finalized $true "B-FINALIZE"
  Assert-Equal $finalized.retainedAudit $true "B-FINALIZE-AUDIT"
  Assert-Equal (Test-Path -LiteralPath $businessPath) $false "B-FINALIZE-BUSINESS-MANIFEST"
  Assert-Equal (Test-Path -LiteralPath $fixtureManifestPath) $false "B-FINALIZE-FIXTURE-MANIFEST"
  Pass "B-FINALIZE"

  Write-CampusFixtureManifest -Path $fixtureManifestPath -Manifest $fixtureManifest
  $script:inventoryJson = InventoryJson $runId $fixturePlan.room.id
  $normalized = ConvertTo-CampusBusinessInventoryRecords -Inventory ($script:inventoryJson | ConvertFrom-Json)
  $manifest = New-CampusBusinessManifest -Plan (New-CampusBusinessPlan -Root $testRoot `
    -StatePath $statePath -FixtureManifest $fixtureManifest) `
    -InventoryRecords $normalized -ForeignReferences $normalized.ForeignReferences `
    -Observations @()
  Write-CampusBusinessManifest -Path $businessPath -Manifest $manifest `
    -Plan (New-CampusBusinessPlan -Root $testRoot -StatePath $statePath -FixtureManifest $fixtureManifest)
  $script:inventoryJson = '{"repairOrders":[],"repairSteps":[],"repairCommands":[],"repairEscalations":[],"roomApplications":[],"applicationSteps":[],"reservations":[],"roomHolds":[],"repairBlocks":[],"affectedApplications":[],"holdAttempts":[],"cancelledSources":[],"notifications":[],"foreignReferences":[],"finalizedAuditCount":1}'
  $already = Invoke-CampusBusinessFinalize -Root $testRoot -StatePath $statePath `
    -AllowDatabaseWrites -AllowBusinessDataDeletion -ProcessStateProbe { $true } `
    -ProcessExecutor $executor
  Assert-Equal $already.alreadyFinalized $true "B-FINALIZE-COMMITTED-RECOVERY"
  Assert-Equal (Test-Path -LiteralPath $businessPath) $false "B-FINALIZE-COMMITTED-MANIFEST"
  Pass "B-FINALIZE-COMMITTED-RECOVERY"

  # Test inventory drift detection & safe offline refresh
  Write-CampusFixtureManifest -Path $fixtureManifestPath -Manifest $fixtureManifest
  $script:inventoryJson = InventoryJson $runId $fixturePlan.room.id
  $null = Invoke-CampusBusinessInventory -Root $testRoot -StatePath $statePath -ProcessExecutor $executor
  $driftedJson = $script:inventoryJson.Replace('"repairSteps":[11,12]', '"repairSteps":[11,12,13]')
  $script:inventoryJson = $driftedJson
  Expect-FixedFailure {
    Invoke-CampusBusinessFinalize -Root $testRoot -StatePath $statePath `
      -AllowDatabaseWrites -AllowBusinessDataDeletion -ProcessStateProbe { $true } `
      -ProcessExecutor $executor
  } "Business inventory changed. Refresh the business manifest." "B-INVENTORY-DRIFT-REJECTED"
  Assert-Equal (Test-Path -LiteralPath $businessPath) $true "B-INVENTORY-DRIFT-PRESERVED"
  $refreshed = Invoke-CampusBusinessInventory -Root $testRoot -StatePath $statePath -ProcessExecutor $executor
  Assert-Equal @($refreshed.records.repairSteps).Count 3 "B-INVENTORY-OFFLINE-REFRESH-STEPS"
  $finalizedAfterRefresh = Invoke-CampusBusinessFinalize -Root $testRoot -StatePath $statePath `
    -AllowDatabaseWrites -AllowBusinessDataDeletion -ProcessStateProbe { $true } `
    -ProcessExecutor $executor
  Assert-Equal $finalizedAfterRefresh.finalized $true "B-INVENTORY-REFRESH-FINALIZE"
  Pass "B-INVENTORY-OFFLINE-REFRESH"

  # Verify SQL in-transaction user/timeout/exact-PK/foreign-reference guards
  Write-CampusFixtureManifest -Path $fixtureManifestPath -Manifest $fixtureManifest
  $ctx = Get-CampusBusinessContext -Root $testRoot -StatePath $statePath
  $invSql = Get-CampusBusinessInventorySql -Context $ctx
  $sampleManifest = New-CampusBusinessManifest -Plan $ctx.Plan `
    -InventoryRecords (ConvertTo-CampusBusinessInventoryRecords -Inventory ((InventoryJson $runId $fixturePlan.room.id) | ConvertFrom-Json)) `
    -ForeignReferences @() -Observations @() -Lifecycle "FINALIZING"
  $finSql = Get-CampusBusinessFinalizeSql -Context $ctx -Manifest $sampleManifest
  foreach ($marker in @(
    "SET LOCAL lock_timeout = '10000';",
    "SET LOCAL statement_timeout = '45000';",
    "current_user <> 'campus_smoke'",
    "DELETE FROM repair_step WHERE seq IN",
    "DELETE FROM repair_command WHERE (order_id,operation) IN",
    "DELETE FROM seat_repair_affected_application WHERE",
    "reporter NOT IN",
    "technician IS NOT NULL AND technician NOT IN"
  )) {
    if (-not $finSql.Contains($marker)) {
      throw "B-SQL-GUARD missing $marker"
    }
  }
  if (-not $invSql.Contains("OR (technician IS NOT NULL AND technician NOT IN") -or
      -not $invSql.Contains("foreign actor in owned repair step") -or
      -not $invSql.Contains("seat_repair_affected_application")) {
    throw "B-INVENTORY-FOREIGN-SQL failed"
  }
  Pass "B-SQL-IN-TX-USER-TIMEOUT-AND-EXACT-PKS"

  # Verify ordinary fixture-finalize.ps1 does not accept -AllowBusinessDataDeletion
  $normalFinalizePath = Join-Path (Split-Path -Parent $PSScriptRoot) "fixture-finalize.ps1"
  $normalFinalizeSource = Get-Content -Raw -Encoding utf8 $normalFinalizePath
  if ($normalFinalizeSource.Contains("AllowBusinessDataDeletion")) {
    throw "B-NORMAL-FINALIZE-SEPARATION failed"
  }
  Pass "B-NORMAL-FINALIZE-SEPARATION"

  # Verify large SQL payloads (>32KB Windows CreateProcess limit) are executed via -f temp file and cleaned up
  $largeSql = "SELECT '" + ("x" * 40000) + "';"
  $capturedSqlFile = $null
  $capturedFileContent = $null
  $capturedArgs = $null
  [void](Invoke-CampusFixturePsql -Purpose "LargeSqlTest" -Context $ctx -Sql $largeSql -ProcessExecutor {
    param($spec)
    $script:largeSqlTestFile = $spec.SqlFilePath
    $script:largeSqlTestContent = [IO.File]::ReadAllText($spec.SqlFilePath, [System.Text.Encoding]::UTF8)
    $script:largeSqlTestArgs = $spec.Arguments
    return [pscustomobject]@{ ExitCode = 0; StdOut = "OK`n"; StdErr = "" }
  })
  if (-not $script:largeSqlTestArgs.Contains("-f ") -or
      $script:largeSqlTestArgs.Length -ge 1024 -or
      $script:largeSqlTestContent -cne $largeSql -or
      (Test-Path -LiteralPath $script:largeSqlTestFile)) {
    throw "B-PSQL-LARGE-SQL-FILE-MODE failed"
  }
  Pass "B-PSQL-LARGE-SQL-FILE-MODE"

  Write-Output "SUMMARY passed=$($script:passed) failed=0"
} finally {
  if ($null -eq $oldPsql) {
    Remove-Item Env:CAMPUS_PSQL -ErrorAction SilentlyContinue
  } else {
    $env:CAMPUS_PSQL = $oldPsql
  }
  $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
  $resolvedTestRoot = [IO.Path]::GetFullPath($testRoot)
  if ($resolvedTestRoot.StartsWith($tempRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
    Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force -ErrorAction SilentlyContinue
  }
}
