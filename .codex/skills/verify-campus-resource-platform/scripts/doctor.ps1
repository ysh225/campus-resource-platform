param(
  [switch]$ReuseCurrent
)

. (Join-Path $PSScriptRoot "common.ps1")

$root = Find-CampusRoot
$config = Read-CampusEnv $root
$checks = [ordered]@{}
$checks.repoRoot = $root
$checks.commit = (& git rev-parse HEAD).Trim()
$checks.branch = (& git branch --show-current).Trim()
$java = if ($env:JAVA_HOME) { Join-Path $env:JAVA_HOME "bin/java.exe" } else { (Get-Command java.exe -ErrorAction SilentlyContinue).Source }
$psql = if ($env:CAMPUS_PSQL) { $env:CAMPUS_PSQL } else { (Get-Command psql.exe -ErrorAction SilentlyContinue).Source }
$checks.tools = [ordered]@{
  java = $java
  node = (Get-Command node.exe -ErrorAction SilentlyContinue).Source
  npm = (Get-Command npm.cmd -ErrorAction SilentlyContinue).Source
  python = (Get-Command python.exe -ErrorAction SilentlyContinue).Source
  psql = $psql
  playwright = (Get-Command playwright-cli.cmd -ErrorAction SilentlyContinue).Source
}
$checks.services = [ordered]@{}
foreach ($port in 8091,8092,8093,8094,18171) {
  $url = if ($port -eq 18171) { "http://127.0.0.1:$port/health" } else { "http://127.0.0.1:$port/actuator/health/readiness" }
  $checks.services["$port"] = (Test-Http $url 3)
}
$checks.frontend5176 = (Test-Http "http://127.0.0.1:5176" 2)
$checks.mailpit8125 = (Test-Http "http://127.0.0.1:8125/api/v1/webui" 2)
$checks.frontendEnvExists = (Test-Path (Join-Path $root "frontend/.env.verification.local"))
$checks.frontendNodeModules = (Test-Path (Join-Path $root "frontend/node_modules"))
$checks.trackedChanges = ((& git status --porcelain) -join "`n")
$checks.database = $false
if ($checks.tools.psql -and $config["CAMPUS_SMOKE_DB_URL"]) {
  $uri = [uri]$config["CAMPUS_SMOKE_DB_URL"]
  $previousPassword = $env:PGPASSWORD
  try {
    $env:PGPASSWORD = $config["CAMPUS_SMOKE_DB_PASSWORD"]
    $db = & $checks.tools.psql -w -h $uri.Host -p $uri.Port -U $config["CAMPUS_SMOKE_DB_USER"] `
      -d $uri.AbsolutePath.TrimStart("/") -Atc "select current_database()" 2>$null
    $checks.database = ($LASTEXITCODE -eq 0 -and $db -eq "campus_smoke")
  } finally {
    if ($null -eq $previousPassword) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue } else { $env:PGPASSWORD = $previousPassword }
  }
}
$previousErrorAction = $ErrorActionPreference
$ErrorActionPreference = "Continue"
try {
  $checks.playwrightVersion = if ($checks.tools.playwright) { (& cmd /c playwright-cli.cmd --version).Trim() } else { $null }
  $checks.javaVersion = if ($checks.tools.java) { (& $checks.tools.java -version 2>&1 | Select-Object -First 1).ToString() } else { $null }
  $checks.nodeVersion = if ($checks.tools.node) { (& $checks.tools.node --version).Trim() } else { $null }
} finally {
  $ErrorActionPreference = $previousErrorAction
}
$checks.required = @("8091", "8092", "8093", "8094", "18171", "frontend5176", "database")
$checks.ready = $true
foreach ($key in $checks.required) {
  if ($key -in @("frontend5176")) {
    if (-not $checks.frontend5176) { $checks.ready = $false }
  } elseif ($key -eq "database") {
    if (-not $checks.database) { $checks.ready = $false }
  } elseif (-not $checks.services[$key]) { $checks.ready = $false }
}
if (-not $checks.mailpit8125) { $checks.ready = $false }
$checks | ConvertTo-Json -Depth 8
if (-not $checks.ready) { exit 1 }
