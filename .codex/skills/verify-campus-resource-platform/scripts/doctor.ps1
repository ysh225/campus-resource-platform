. (Join-Path $PSScriptRoot "common.ps1")

$root = Find-CampusRoot
$checks = [ordered]@{
  repoRoot = $root
  commit = (& git rev-parse HEAD).Trim()
  branch = (& git branch --show-current).Trim()
  tools = [ordered]@{}
  services = [ordered]@{}
  servicesReady = $false
  frontend5176 = $false
  mailpit8125 = $false
  frontendEnvExists = $false
  frontendNodeModules = $false
  trackedChanges = ((& git status --porcelain) -join "`n")
  javaPath = $null
  javaVersion = $null
  javaMajorVersion = $null
  playwrightVersion = $null
  nodeVersion = $null
  databaseConfigured = $false
  databaseUrlAllowed = $false
  database = $false
  databaseIdentityVerified = $false
  databaseIdentity = $null
  reuseEligible = $false
  stateSchemaVersion = $null
  stateRunId = $null
  stateManifestValid = $null
  stateProcessesVerified = $null
  stateTrusted = $null
  stateProcessCount = $null
  recoveryRecordExists = $false
  handoffRecordExists = $false
  required = @("8091", "8092", "8093", "8094", "18171", "frontend5176", "database")
}

$defaultStatePath = Get-CampusDefaultStatePath -Root $root
$hasPrimaryState = Test-Path -LiteralPath $defaultStatePath -PathType Leaf
$checks.recoveryRecordExists = Test-Path -LiteralPath (Get-CampusRecoveryPath -StatePath $defaultStatePath) -PathType Leaf
$defaultStateDirectory = Split-Path -Parent $defaultStatePath
$checks.handoffRecordExists = @(
  Get-ChildItem -LiteralPath $defaultStateDirectory -Filter "handoff-*.json" -File -ErrorAction SilentlyContinue
).Count -gt 0
if ($hasPrimaryState -or $checks.recoveryRecordExists -or $checks.handoffRecordExists) {
  try {
    $runState = Read-CampusEffectiveRunState -StatePath $defaultStatePath -ExpectedRepoRoot $root
    $checks.stateSchemaVersion = $runState.schemaVersion
    $checks.stateRunId = $runState.runId
    $checks.stateManifestValid = $true
    $checks.stateProcessCount = @($runState.processes).Count
    $checks.stateProcessesVerified = Test-CampusRunStateLiveProcesses -State $runState
    $checks.stateTrusted = $checks.stateManifestValid -and $checks.stateProcessesVerified
  } catch {
    $checks.stateManifestValid = $false
    $checks.stateProcessesVerified = $false
    $checks.stateTrusted = $false
  }
}

$java = $null
$psql = if ($env:CAMPUS_PSQL) {
  if (Test-Path -LiteralPath $env:CAMPUS_PSQL -PathType Leaf) { (Resolve-Path $env:CAMPUS_PSQL).Path } else { $null }
} else {
  (Get-Command psql.exe -CommandType Application -ErrorAction SilentlyContinue).Source
}
$checks.tools = [ordered]@{
  java = $java
  node = (Get-Command node.exe -CommandType Application -ErrorAction SilentlyContinue).Source
  npm = (Get-Command npm.cmd -CommandType Application -ErrorAction SilentlyContinue).Source
  python = (Get-Command python.exe -CommandType Application -ErrorAction SilentlyContinue).Source
  psql = $psql
  playwright = (Get-Command playwright-cli.cmd -CommandType Application -ErrorAction SilentlyContinue).Source
}

$config = $null
$target = $null
try {
  $allowed = @(
    "CAMPUS_SMOKE_DB_URL",
    "CAMPUS_SMOKE_DB_USER",
    "CAMPUS_SMOKE_DB_PASSWORD"
  )
  $config = Read-CampusEnvValues -Root $root -AllowedKeys $allowed
  $checks.databaseConfigured = @(
    $allowed | Where-Object {
      $config.ContainsKey($_) -and -not [string]::IsNullOrWhiteSpace([string]$config[$_])
    }
  ).Count -eq $allowed.Count
  if ($checks.databaseConfigured) {
    $target = Resolve-SafeTestJdbcUrl -JdbcUrl $config["CAMPUS_SMOKE_DB_URL"]
    $checks.databaseUrlAllowed = $true
  }
} catch {
  $checks.databaseUrlAllowed = $false
  $target = $null
}

try {
  $javaRuntime = Resolve-JavaExecutable
  $java = $javaRuntime.ExecutablePath
  $checks.tools.java = $java
  $checks.javaPath = $java
  $checks.javaVersion = $javaRuntime.VersionLine
  $checks.javaMajorVersion = $javaRuntime.MajorVersion
} catch {
  $checks.javaMajorVersion = $null
}

if ($checks.tools.node) {
  try {
    $nodeEnvironment = New-CampusSystemEnvironment -ExecutablePath $checks.tools.node
    $nodeProbe = Invoke-IsolatedProcess -FileName $checks.tools.node -Arguments "--version" `
      -WorkingDirectory $root -Environment $nodeEnvironment -TimeoutSeconds 10
    if ($nodeProbe.ExitCode -eq 0) {
      $checks.nodeVersion = ([string]$nodeProbe.StdOut).Trim()
    }
  } catch {
    $checks.nodeVersion = $null
  }
}
if ($checks.tools.playwright) {
  try {
    $systemRoot = [Environment]::GetEnvironmentVariable("SystemRoot", "Process")
    $cmdExe = Join-Path $systemRoot "System32\cmd.exe"
    $pwEnvironment = New-CampusSystemEnvironment -ExecutablePath $checks.tools.playwright
    if ($checks.tools.node) {
      $pwEnvironment["PATH"] = "$(Split-Path -Parent $checks.tools.node);$($pwEnvironment["PATH"])"
    }
    $pwProbe = Invoke-IsolatedProcess -FileName $cmdExe `
      -Arguments ("/d /c " + (ConvertTo-WindowsCommandLineArgument $checks.tools.playwright) + " --version") `
      -WorkingDirectory $root -Environment $pwEnvironment -TimeoutSeconds 10
    if ($pwProbe.ExitCode -eq 0) {
      $firstLine = (([string]$pwProbe.StdOut) -split "\r?\n" |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
        Select-Object -First 1)
      if ($null -ne $firstLine) {
        $checks.playwrightVersion = ([string]$firstLine).Trim()
      }
    }
  } catch {
    $checks.playwrightVersion = $null
  }
}

if ($psql -and $config -and $target) {
  try {
    $query = "SELECT current_database(), COALESCE(host(inet_server_addr()), ''), COALESCE(inet_server_port()::text, '')"
    $psqlArguments = @(
      "-X",
      "-w",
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
    $result = Invoke-IsolatedProcess -FileName $psql -Arguments $psqlArguments `
      -WorkingDirectory $root -Environment $psqlEnvironment -TimeoutSeconds 10
    $checks.databaseIdentity = Test-DatabaseIdentity -ProcessResult $result -ExpectedHost $target.Host `
      -ExpectedPort $target.Port -ExpectedDatabase $target.DatabaseName
    $checks.databaseIdentityVerified = $true
    $checks.database = $true
  } catch {
    $checks.databaseIdentity = $null
    $checks.databaseIdentityVerified = $false
    $checks.database = $false
  }
}

foreach ($port in 8091,8092,8093,8094,18171) {
  $url = if ($port -eq 18171) {
    "http://127.0.0.1:$port/health"
  } else {
    "http://127.0.0.1:$port/actuator/health/readiness"
  }
  $checks.services["$port"] = (Test-SpringHealth $url 3)
}
$checks.servicesReady = -not ($checks.services.Values -contains $false)
$checks.frontend5176 = (Test-Http "http://127.0.0.1:5176" 2)
$checks.mailpit8125 = (Test-Http "http://127.0.0.1:8125/api/v1/webui" 2)
$checks.frontendEnvExists = (Test-Path (Join-Path $root "frontend/.env.verification.local"))
$checks.frontendNodeModules = (Test-Path (Join-Path $root "frontend/node_modules"))
$checks.reuseEligible = $false

$checks.ready = $checks.databaseConfigured -and
  $checks.databaseUrlAllowed -and
  $checks.javaMajorVersion -eq 21 -and
  $checks.databaseIdentityVerified -and
  $checks.servicesReady -and
  $checks.frontend5176 -and
  $checks.mailpit8125

$checks | ConvertTo-Json -Depth 8
if (-not $checks.ready) { exit 1 }
