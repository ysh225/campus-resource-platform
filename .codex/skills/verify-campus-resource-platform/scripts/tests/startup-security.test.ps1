$ErrorActionPreference = "Stop"
. (Join-Path (Split-Path -Parent $PSScriptRoot) "common.ps1")

$script:passed = 0
function Pass([string]$id) {
  $script:passed++
  Write-Output "PASS $id"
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

$testRoot = Join-Path ([IO.Path]::GetTempPath()) ("campus-startup-security-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $testRoot | Out-Null
try {
  $envPath = Join-Path $testRoot ".env.local"
  [IO.File]::WriteAllLines($envPath, @(
    "CAMPUS_SMOKE_DB_URL=jdbc:postgresql://127.0.0.1:5432/campus_smoke",
    "CAMPUS_SMOKE_DB_USER=campus_smoke",
    "CAMPUS_SMOKE_DB_PASSWORD=SMOKE_PASSWORD",
    "CAMPUS_DEMO_PASSWORD=DEMO_PASSWORD",
    "CAMPUS_DB_URL=DAILY_DATABASE_MARKER",
    "SPRING_DATASOURCE_URL=SPRING_MARKER"
  ), [Text.UTF8Encoding]::new($false))

  $allowed = @(
    "CAMPUS_SMOKE_DB_URL",
    "CAMPUS_SMOKE_DB_USER",
    "CAMPUS_SMOKE_DB_PASSWORD",
    "CAMPUS_DEMO_PASSWORD"
  )
  $values = Read-CampusEnvValues -Root $testRoot -AllowedKeys $allowed -RequiredKeys $allowed
  if ($values.Count -ne 4 -or
      $values.ContainsKey("CAMPUS_DB_URL") -or
      $values.ContainsKey("SPRING_DATASOURCE_URL")) {
    throw "C-ENV-ALLOWLIST failed"
  }
  Pass "C-ENV-ALLOWLIST"

  [IO.File]::WriteAllLines($envPath, @(
    "CAMPUS_SMOKE_DB_URL=jdbc:postgresql://127.0.0.1:5432/campus_smoke",
    "CAMPUS_SMOKE_DB_URL=jdbc:postgresql://127.0.0.1:5432/campus_smoke"
  ), [Text.UTF8Encoding]::new($false))
  Expect-SafeFailure {
    Read-CampusEnvValues -Root $testRoot -AllowedKeys @("CAMPUS_SMOKE_DB_URL")
  } "Duplicate environment key: CAMPUS_SMOKE_DB_URL" "C-ENV-DUPLICATE"

  [IO.File]::WriteAllLines($envPath, @(
    "CAMPUS_SMOKE_DB_URL=jdbc:postgresql://127.0.0.1:5432/campus_smoke",
    "campus_smoke_db_url=jdbc:postgresql://127.0.0.1:5432/campus_smoke"
  ), [Text.UTF8Encoding]::new($false))
  Expect-SafeFailure {
    Read-CampusEnvValues -Root $testRoot -AllowedKeys @("CAMPUS_SMOKE_DB_URL")
  } "Environment key case mismatch: CAMPUS_SMOKE_DB_URL" "C-ENV-CASE-CONFLICT"

  [IO.File]::WriteAllLines($envPath, @(
    "CAMPUS_SMOKE_DB_URL=jdbc:postgresql://127.0.0.1:5432/campus_smoke"
  ), [Text.UTF8Encoding]::new($false))
  Expect-SafeFailure {
    Read-CampusEnvValues -Root $testRoot -AllowedKeys @("CAMPUS_SMOKE_DB_URL", "CAMPUS_SMOKE_DB_USER") `
      -RequiredKeys @("CAMPUS_SMOKE_DB_URL", "CAMPUS_SMOKE_DB_USER")
  } "Missing required environment key: CAMPUS_SMOKE_DB_USER" "C-ENV-MISSING"

  Expect-SafeFailure {
    Assert-DatabaseWriteAuthorization
  } "Database writes are disabled. Pass -AllowDatabaseWrites only after explicit approval." "C-WRITE-GATE"

  Assert-DatabaseWriteAuthorization -AllowDatabaseWrites
  Pass "C-WRITE-GATE-AUTHORIZED"

  $startText = Get-Content -Raw -Encoding utf8 (Join-Path (Split-Path -Parent $PSScriptRoot) "start-backend.ps1")
  $gateIndex = $startText.IndexOf("Assert-DatabaseWriteAuthorization", [System.StringComparison]::Ordinal)
  $javaIndex = $startText.IndexOf("Resolve-JavaExecutable", [System.StringComparison]::Ordinal)
  $identityIndex = $startText.IndexOf("Test-DatabaseIdentity", [System.StringComparison]::Ordinal)
  $bootstrapIndex = $startText.IndexOf("bootstrapResult", [System.StringComparison]::Ordinal)
  $serviceIndex = $startText.IndexOf("`$seat = Start-JavaService", [System.StringComparison]::Ordinal)
  $rollbackIndex = $startText.IndexOf("Invoke-CampusStartupRollback", [System.StringComparison]::Ordinal)
  if ($gateIndex -lt 0 -or $javaIndex -le $gateIndex -or $identityIndex -le $javaIndex -or
      $bootstrapIndex -le $identityIndex -or $serviceIndex -le $bootstrapIndex -or
      $rollbackIndex -lt 0) {
    throw "C-SECURITY-ORDER failed"
  }
  Pass "C-SECURITY-ORDER"

  $java = Join-Path $PSHOME "powershell.exe"
  $databaseUrl = "jdbc:postgresql://127.0.0.1:5432/campus_smoke"
  $bootstrap = New-IsolatedProcessEnvironment -Role Bootstrap -ExecutablePath $java `
    -DatabaseUrl $databaseUrl -DatabaseUser "campus_smoke" -DatabasePassword "SMOKE_PASSWORD" `
    -DemoPassword "DEMO_PASSWORD"
  if ($bootstrap["SPRING_FLYWAY_ENABLED"] -cne "true" -or
      $bootstrap.ContainsKey("SERVER_PORT") -or
      $bootstrap.ContainsKey("CAMPUS_INTERNAL_TOKEN")) {
    throw "C-BOOTSTRAP-ENV failed"
  }
  Pass "C-BOOTSTRAP-ENV"

  $approval = New-IsolatedProcessEnvironment -Role Approval -ExecutablePath $java `
    -DatabaseUrl $databaseUrl -DatabaseUser "campus_smoke" -DatabasePassword "SMOKE_PASSWORD" `
    -DemoInstant "2026-12-07T01:00:00Z" -InternalToken "INTERNAL_TOKEN" -ServerPort 8093 `
    -SeatUrl "http://127.0.0.1:8092"
  if ($approval["SPRING_FLYWAY_ENABLED"] -cne "false" -or
      $approval["CAMPUS_SEAT_URL"] -cne "http://127.0.0.1:8092" -or
      $approval.ContainsKey("CAMPUS_APPROVAL_URL") -or
      $approval.ContainsKey("CAMPUS_REPAIR_URL")) {
    throw "C-APPROVAL-ENV failed"
  }
  Pass "C-APPROVAL-ENV"

  $repair = New-IsolatedProcessEnvironment -Role Repair -ExecutablePath $java `
    -DatabaseUrl $databaseUrl -DatabaseUser "campus_smoke" -DatabasePassword "SMOKE_PASSWORD" `
    -DemoInstant "2026-12-07T01:00:00Z" -InternalToken "INTERNAL_TOKEN" -ServerPort 8094 `
    -SeatUrl "http://127.0.0.1:8092" -ApprovalUrl "http://127.0.0.1:8093"
  if ($repair["SPRING_FLYWAY_ENABLED"] -cne "false" -or
      $repair["CAMPUS_SEAT_URL"] -cne "http://127.0.0.1:8092" -or
      $repair["CAMPUS_APPROVAL_URL"] -cne "http://127.0.0.1:8093") {
    throw "C-REPAIR-ENV failed"
  }
  Pass "C-REPAIR-ENV"

  if ($startText.Contains("`$env:CAMPUS_DB_")) {
    throw "C-PARENT-ENV failed"
  }
  Pass "C-PARENT-ENV"

  Write-Output "SUMMARY passed=$($script:passed) failed=0"
} finally {
  $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
  $resolvedTestRoot = [IO.Path]::GetFullPath($testRoot)
  if ($resolvedTestRoot.StartsWith($tempRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
    Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force -ErrorAction SilentlyContinue
  }
}
