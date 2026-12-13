$ErrorActionPreference = "Stop"
. (Join-Path (Split-Path -Parent $PSScriptRoot) "fixtures.ps1")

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

function Expect-SafeFailure([scriptblock]$action, [string]$expected, [string]$id) {
  $rejected = $false
  try {
    & $action | Out-Null
  } catch {
    $rejected = $true
    if ($_.Exception.Message -cne $expected) {
      throw "$id returned an unsafe error"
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

function ValidationJson($plan, [hashtable]$permissionOverrides = @{}) {
  $accountPermissions = [ordered]@{}
  foreach ($account in @($plan.accounts)) {
    $name = [string]$account.username
    if ($permissionOverrides.ContainsKey($name)) {
      $accountPermissions[$name] = @($permissionOverrides[$name] | Sort-Object)
    } else {
      $accountPermissions[$name] = @($account.permissions | Sort-Object)
    }
  }
  return ([ordered]@{
    accountCount = 6
    usernames = @($plan.accounts | ForEach-Object { [string]$_.username } | Sort-Object)
    studentCount = 2
    staffCount = 4
    roomMatch = $true
    seatCount = 2
    managerMatch = $true
    dispatcherPermission = $true
    techAPermission = $true
    techBPermission = $true
    adminPermission = $true
    reporterPermissions = 2
    grantAccountCount = 4
    auditCount = 1
    accountPermissions = $accountPermissions
  } | ConvertTo-Json -Compress -Depth 6)
}

$testRoot = Join-Path ([IO.Path]::GetTempPath()) ("campus-fixture-security-" + [guid]::NewGuid().ToString("N"))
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

  $target = [pscustomobject]@{
    Host = "127.0.0.1"
    Port = 5432
    DatabaseName = "campus_smoke"
  }
  $runA = "11111111111111111111111111111111"
  $runB = "22222222222222222222222222222222"
  $planA = New-CampusFixturePlan -RunId $runA -Root $testRoot -TargetDatabase $target
  $planB = New-CampusFixturePlan -RunId $runB -Root $testRoot -TargetDatabase $target
  if ($planA.room.id -ceq $planB.room.id -or
      (@($planA.accounts | ForEach-Object { $_.username }) -join "`n") -ceq
      (@($planB.accounts | ForEach-Object { $_.username }) -join "`n")) {
    throw "F-PLAN-UNIQUE failed"
  }
  Pass "F-PLAN-UNIQUE"

  $state = New-CampusRunState -Root $testRoot -TargetDatabase $target -RunId $runA
  $statePath = Join-Path $testRoot "state.json"
  Save-CampusRunState -StatePath $statePath -State $state -ExpectedRepoRoot $testRoot
  $manifestPath = Get-CampusFixtureManifestPath -StatePath $statePath

  $script:calls = 0
  Expect-SafeFailure {
    Invoke-CampusFixturePrepare -Root $testRoot -StatePath $statePath -ProcessExecutor {
      param($spec)
      $script:calls++
      Result 0
    }
  } "Database writes are disabled. Pass -AllowDatabaseWrites only after explicit approval." "F-WRITE-GATE"
  Assert-Equal $script:calls 0 "F-WRITE-GATE-NO-IO"
  Pass "F-WRITE-GATE-NO-IO"

  [IO.File]::WriteAllLines((Join-Path $testRoot ".env.local"), @(
    "CAMPUS_SMOKE_DB_URL=jdbc:postgresql://10.0.0.8:5432/campus_smoke",
    "CAMPUS_SMOKE_DB_USER=campus_smoke",
    "CAMPUS_SMOKE_DB_PASSWORD=SMOKE_PASSWORD_MARKER",
    "CAMPUS_DEMO_PASSWORD=DEMO_PASSWORD_MARKER"
  ), [Text.UTF8Encoding]::new($false))
  $script:calls = 0
  Expect-SafeFailure {
    Invoke-CampusFixturePrepare -Root $testRoot -StatePath $statePath -AllowDatabaseWrites `
      -ProcessExecutor {
        param($spec)
        $script:calls++
        Result 0
      }
  } "Unsafe test JDBC URL. Expected jdbc:postgresql://127.0.0.1:5432/campus_smoke." "F-REMOTE-TARGET"
  Assert-Equal $script:calls 0 "F-REMOTE-TARGET-NO-IO"
  Pass "F-REMOTE-TARGET-NO-IO"

  [IO.File]::WriteAllLines((Join-Path $testRoot ".env.local"), @(
    "CAMPUS_SMOKE_DB_URL=jdbc:postgresql://127.0.0.1:5432/campus_smoke",
    "CAMPUS_SMOKE_DB_USER=campus_smoke",
    "CAMPUS_SMOKE_DB_PASSWORD=SMOKE_PASSWORD_MARKER",
    "CAMPUS_DEMO_PASSWORD=DEMO_PASSWORD_MARKER"
  ), [Text.UTF8Encoding]::new($false))

  $script:inventoryCount = 0
  $executor = {
    param($spec)
    $script:seenPurposes += [string]$spec.Purpose
    switch ([string]$spec.Purpose) {
      "Identity" { return Result 0 "campus_smoke|127.0.0.1|5432" }
      "Inventory" {
        $script:inventoryCount++
        if ($script:inventoryScenario -eq "empty") {
          return Result 0 '{"accountCount":0,"buildingCount":0,"roomCount":0,"seatCount":0,"auditCount":0,"preparedAuditCount":0,"finalizedAuditCount":0}'
        }
        if ($script:inventoryScenario -eq "prepared_no_data") {
          return Result 0 '{"accountCount":0,"buildingCount":0,"roomCount":0,"seatCount":0,"auditCount":1,"preparedAuditCount":1,"finalizedAuditCount":0}'
        }
        return Result 0 '{"accountCount":6,"buildingCount":1,"roomCount":1,"seatCount":2,"auditCount":1,"preparedAuditCount":1,"finalizedAuditCount":0}'
      }
      "Prepare" {
        if ($script:prepareScenario -eq "fail") {
          return Result 1 "" "SMOKE_PASSWORD_MARKER"
        }
        return Result 0 "PREPARED"
      }
      "Validate" {
        if ($script:validateScenario -eq "invalid") {
          return Result 0 '{"accountCount":1}'
        }
        return Result 0 (ValidationJson $planA)
      }
      "Finalize" {
        if ($script:finalizeScenario -eq "blocked") {
          return Result 1 "" "business data"
        }
        return Result 0 "FINALIZED"
      }
      default { return Result 1 }
    }
  }
  $script:seenPurposes = @()
  $script:inventoryScenario = "empty"
  $script:prepareScenario = "ok"
  $script:validateScenario = "ok"
  $manifest = Invoke-CampusFixturePrepare -Root $testRoot -StatePath $statePath `
    -AllowDatabaseWrites -ProcessExecutor $executor
  Assert-Equal $manifest.lifecycle "READY" "F-PREPARE-READY"
  Assert-Equal (Test-Path -LiteralPath $manifestPath) $true "F-PREPARE-MANIFEST"
  $manifestText = Get-Content -Raw -Encoding utf8 $manifestPath
  if ($manifestText.Contains("SMOKE_PASSWORD_MARKER") -or
      $manifestText.Contains("DEMO_PASSWORD_MARKER")) {
    throw "F-PREPARE-SECRET failed"
  }
  Pass "F-PREPARE"
  Pass "F-PREPARE-SECRET"

  $script:seenPurposes = @()
  $script:inventoryScenario = "empty"
  Expect-SafeFailure {
    Invoke-CampusFixturePrepare -Root $testRoot -StatePath $statePath -AllowDatabaseWrites `
      -ProcessExecutor $executor
  } "A fixture manifest already exists for this verification state." "F-MANIFEST-CONFLICT"
  Assert-Equal $script:seenPurposes.Count 0 "F-MANIFEST-CONFLICT-NO-IO"
  Pass "F-MANIFEST-CONFLICT-NO-IO"

  $validated = Invoke-CampusFixtureValidate -Root $testRoot -StatePath $statePath `
    -ProcessExecutor $executor
  Assert-Equal $validated.Manifest.lifecycle "READY" "F-VALIDATE"
  Pass "F-VALIDATE"

  $script:calls = 0
  Expect-SafeFailure {
    Invoke-CampusFixtureFinalize -Root $testRoot -StatePath $statePath -ProcessExecutor {
      param($spec)
      $script:calls++
      Result 0
    }
  } "Database writes are disabled. Pass -AllowDatabaseWrites only after explicit approval." "F-FINALIZE-GATE"
  Assert-Equal $script:calls 0 "F-FINALIZE-GATE-NO-IO"
  Pass "F-FINALIZE-GATE-NO-IO"

  $script:inventoryScenario = "empty"
  $script:prepareScenario = "ok"
  $script:validateScenario = "ok"
  $script:finalizeScenario = "blocked"
  Expect-SafeFailure {
    Invoke-CampusFixtureFinalize -Root $testRoot -StatePath $statePath `
      -AllowDatabaseWrites -ProcessExecutor $executor
  } "Fixture finalization failed. The manifest was preserved." "F-FINALIZE-BLOCKED"
  Assert-Equal (Test-Path -LiteralPath $manifestPath) $true "F-FINALIZE-BLOCKED-MANIFEST"
  Pass "F-FINALIZE-BLOCKED-MANIFEST"

  $script:finalizeScenario = "ok"
  $finalized = Invoke-CampusFixtureFinalize -Root $testRoot -StatePath $statePath `
    -AllowDatabaseWrites -ProcessExecutor $executor
  Assert-Equal $finalized.finalized $true "F-FINALIZE"
  Assert-Equal (Test-Path -LiteralPath $manifestPath) $false "F-FINALIZE-MANIFEST"
  Pass "F-FINALIZE"

  $script:inventoryScenario = "empty"
  $script:prepareScenario = "ok"
  $script:validateScenario = "ok"
  $script:finalizeScenario = "ok"
  $manifest = Invoke-CampusFixturePrepare -Root $testRoot -StatePath $statePath `
    -AllowDatabaseWrites -ProcessExecutor $executor
  Remove-Item -LiteralPath $manifestPath -Force
  $script:inventoryScenario = "data"
  $recovered = Invoke-CampusFixtureRecovery -Root $testRoot -StatePath $statePath `
    -ProcessExecutor $executor
  Assert-Equal $recovered.recovered $true "F-RECOVER-MISSING"
  Assert-Equal $recovered.lifecycle "READY" "F-RECOVER-LIFECYCLE"
  Assert-Equal (Test-Path -LiteralPath $manifestPath) $true "F-RECOVER-MANIFEST"
  Pass "F-RECOVER-MISSING"

  [IO.File]::WriteAllText($manifestPath, "{}", [Text.UTF8Encoding]::new($false))
  Expect-SafeFailure {
    Invoke-CampusFixtureValidate -Root $testRoot -StatePath $statePath `
      -ProcessExecutor $executor
  } "Invalid or untrusted fixture manifest." "F-CORRUPT-FAIL-CLOSED"

  [IO.File]::WriteAllText((Join-Path $testRoot ".env.local"), @(
    "CAMPUS_SMOKE_DB_URL=jdbc:postgresql://127.0.0.1:5432/campus_smoke",
    "CAMPUS_SMOKE_DB_USER=campus_smoke",
    "CAMPUS_SMOKE_DB_PASSWORD=SMOKE_PASSWORD_MARKER",
    "CAMPUS_DEMO_PASSWORD=DEMO_PASSWORD_MARKER"
  ) -join [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
  Remove-Item -LiteralPath $manifestPath -Force
  $script:inventoryScenario = "empty"
  $script:prepareScenario = "fail"
  $script:validateScenario = "ok"
  Expect-SafeFailure {
    Invoke-CampusFixturePrepare -Root $testRoot -StatePath $statePath `
      -AllowDatabaseWrites -ProcessExecutor $executor
  } "Fixture preparation failed." "F-PREPARE-FAILURE-SANITIZED"
  $failedText = Get-Content -Raw -Encoding utf8 $manifestPath
  if ($failedText.Contains("SMOKE_PASSWORD_MARKER") -or
      $failedText.Contains("DEMO_PASSWORD_MARKER") -or
      $failedText.Contains("business data")) {
    throw "F-PREPARE-FAILURE-NO-SECRET failed"
  }
  Pass "F-PREPARE-FAILURE-NO-SECRET"

  Remove-Item -LiteralPath $manifestPath -Force
  $script:inventoryScenario = "empty"
  $script:prepareScenario = "ok"
  $script:validateScenario = "invalid"
  Expect-SafeFailure {
    Invoke-CampusFixturePrepare -Root $testRoot -StatePath $statePath `
      -AllowDatabaseWrites -ProcessExecutor $executor
  } "Fixture preparation failed." "F-VALIDATION-FAILURE-PRESERVES"
  Assert-Equal (Test-Path -LiteralPath $manifestPath) $true "F-VALIDATION-FAILURE-MANIFEST"
  Pass "F-VALIDATION-FAILURE-MANIFEST"

  $script:inventoryScenario = "data"
  $script:validateScenario = "ok"
  $recoveredFailure = Invoke-CampusFixtureRecovery -Root $testRoot -StatePath $statePath `
    -ProcessExecutor $executor
  Assert-Equal $recoveredFailure.lifecycle "READY" "F-RECOVER-FAILED-PROMOTION"
  Pass "F-RECOVER-FAILED-PROMOTION"

  $prepareSql = Get-CampusFixturePrepareSql -Plan $planA -ExpectedUser "campus_smoke"
  $finalizeSql = Get-CampusFixtureFinalizeSql -Plan $planA -ExpectedUser "campus_smoke"
  foreach ($token in @(
    "SET LOCAL lock_timeout = '10000';",
    "SET LOCAL statement_timeout = '35000';",
    "current_database() <> 'campus_smoke'",
    "host(inet_server_addr())",
    "inet_server_port()",
    "current_user <> 'campus_smoke'"
  )) {
    if (-not $prepareSql.Contains($token) -or -not $finalizeSql.Contains($token)) {
      throw "F-SQL-IN-TX-GUARD failed on $token"
    }
  }
  if (-not $finalizeSql.Contains("action='PREPARED'") -or
      -not $finalizeSql.Contains("action='FINALIZED'") -or
      -not $finalizeSql.Contains("repair_step") -or
      -not $finalizeSql.Contains("room_application_step")) {
    throw "F-SQL-FINALIZE-OWNERSHIP-AND-DEPS failed"
  }
  Pass "F-SQL-IN-TX-IDENTITY-AND-OWNERSHIP"

  $techAName = [string](@($planA.accounts | Where-Object { $_.role -ceq "technicianA" })[0].username)
  $escalatedJson = ValidationJson $planA @{ $techAName = @("REPAIR_WORK", "AUTH_MANAGE") }
  Expect-SafeFailure {
    Assert-CampusFixtureDatabaseValidation -ProcessResult (Result 0 $escalatedJson) -Plan $planA
  } "Fixture database validation failed." "F-PRIVILEGE-ESCALATION-REJECTED"

  $script:inventoryScenario = "prepared_no_data"
  Expect-SafeFailure {
    Invoke-CampusFixtureRecovery -Root $testRoot -StatePath $statePath -ProcessExecutor $executor
  } "Fixture recovery found an incomplete ownership record." "F-RECOVER-PREPARED-WITHOUT-FINALIZED-FAIL-CLOSED"
  Assert-Equal (Test-Path -LiteralPath $manifestPath) $true "F-RECOVER-INCOMPLETE-KEEPS-MANIFEST"
  Pass "F-RECOVER-INCOMPLETE-KEEPS-MANIFEST"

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
