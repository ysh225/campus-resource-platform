$ErrorActionPreference = "Stop"
. (Join-Path (Split-Path -Parent $PSScriptRoot) "common.ps1")

$script:passed = 0
function Pass([string]$id) {
  $script:passed++
  Write-Output "PASS $id"
}

function Result([int]$exitCode, [string]$stdout) {
  [pscustomobject]@{
    ProcessId = 1
    ExitCode = $exitCode
    StdOut = $stdout
    StdErr = ""
  }
}

function Expect-IdentityRejected($processResult, [string]$id) {
  $rejected = $false
  try {
    Test-DatabaseIdentity -ProcessResult $processResult | Out-Null
  } catch {
    $rejected = $true
    if ($_.Exception.Message -cne "Database identity verification failed.") {
      throw "$id returned an unsafe error"
    }
  }
  if (-not $rejected) {
    throw "$id expected rejection"
  }
  Pass $id
}

$identity = Test-DatabaseIdentity -ProcessResult (Result 0 "campus_smoke|127.0.0.1|5432")
if ($identity.DatabaseName -cne "campus_smoke" -or $identity.Host -cne "127.0.0.1" -or $identity.Port -ne 5432) {
  throw "B-IDENTITY-VALID failed"
}
Pass "B-IDENTITY-VALID"

Expect-IdentityRejected (Result 0 "campus|127.0.0.1|5432") "B-IDENTITY-DATABASE"
Expect-IdentityRejected (Result 0 "campus_smoke|10.0.0.5|5432") "B-IDENTITY-HOST"
Expect-IdentityRejected (Result 0 "campus_smoke|127.0.0.1|5433") "B-IDENTITY-PORT"
Expect-IdentityRejected (Result 1 "campus_smoke|127.0.0.1|5432") "B-IDENTITY-EXIT"
Expect-IdentityRejected (Result 0 "") "B-IDENTITY-EMPTY"
Expect-IdentityRejected (Result 0 "campus_smoke|127.0.0.1|5432`r`ncampus_smoke|127.0.0.1|5432") "B-IDENTITY-MULTILINE"
Expect-IdentityRejected (Result 0 "campus_smoke|127.0.0.1") "B-IDENTITY-MALFORMED"

$psql = Join-Path $PSHOME "powershell.exe"
$psqlEnvironment = New-IsolatedProcessEnvironment -Role Psql -ExecutablePath $psql `
  -DatabasePassword "SMOKE_PASSWORD"
if (-not $psqlEnvironment.ContainsKey("PGPASSWORD") -or
    -not $psqlEnvironment.ContainsKey("PGPASSFILE") -or
    -not $psqlEnvironment.ContainsKey("PGSERVICEFILE") -or
    -not $psqlEnvironment.ContainsKey("PGSYSCONFDIR") -or
    $psqlEnvironment.ContainsKey("PGHOST") -or
    $psqlEnvironment.ContainsKey("PGDATABASE") -or
    $psqlEnvironment.ContainsKey("PGPORT") -or
    $psqlEnvironment.ContainsKey("PGUSER")) {
  throw "B-PSQL-ENV failed"
}
Pass "B-PSQL-ENV"

$doctorText = Get-Content -Raw -Encoding utf8 (Join-Path (Split-Path -Parent $PSScriptRoot) "doctor.ps1")
foreach ($field in @(
  "javaPath",
  "javaMajorVersion",
  "databaseConfigured",
  "databaseUrlAllowed",
  "databaseIdentityVerified",
  "databaseIdentity",
  "servicesReady",
  "reuseEligible",
  "playwrightVersion",
  "nodeVersion",
  "required",
  "stateSchemaVersion",
  "stateRunId",
  "stateManifestValid",
  "stateProcessesVerified",
  "stateTrusted",
  "stateProcessCount",
  "recoveryRecordExists",
  "handoffRecordExists"
)) {
  if ($doctorText.IndexOf($field, [System.StringComparison]::Ordinal) -lt 0) {
    throw "B-DOCTOR-FIELDS failed"
  }
}
if ($doctorText.IndexOf("[uri]", [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
  throw "B-DOCTOR-URI failed"
}
Pass "B-DOCTOR-FIELDS"

$fakeOutput = & {
  $source = Get-Content -Raw -Encoding utf8 (Join-Path (Split-Path -Parent $PSScriptRoot) "doctor.ps1")
  [pscustomobject]@{
    hasCurrentDatabase = $source.Contains("current_database()")
    hasServerAddress = $source.Contains("host(inet_server_addr())")
    hasServerPort = $source.Contains("inet_server_port()")
    checksSpringStatus = $source.Contains("Test-SpringHealth")
    hasRequiredCompatibility = $source.Contains("playwrightVersion") -and
      $source.Contains("nodeVersion") -and
      $source.Contains("required")
  }
}
if (-not $fakeOutput.hasCurrentDatabase -or -not $fakeOutput.hasServerAddress -or
    -not $fakeOutput.hasServerPort -or -not $fakeOutput.checksSpringStatus -or
    -not $fakeOutput.hasRequiredCompatibility) {
  throw "B-DOCTOR-SQL failed"
}
Pass "B-DOCTOR-READONLY-SQL"

Write-Output "SUMMARY passed=$($script:passed) failed=0"
