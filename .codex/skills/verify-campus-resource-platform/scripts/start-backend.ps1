param(
  [string]$Root,
  [string]$StatePath,
  [switch]$StartMailpit
)

. (Join-Path $PSScriptRoot "common.ps1")

$root = if ($Root) { (Resolve-Path $Root).Path } else { Find-CampusRoot }
$config = Read-CampusEnv $root
$runDir = Split-Path -Parent $StatePath
New-Item -ItemType Directory -Force -Path $runDir | Out-Null

$required = @("CAMPUS_SMOKE_DB_URL", "CAMPUS_SMOKE_DB_USER", "CAMPUS_SMOKE_DB_PASSWORD", "CAMPUS_DEMO_PASSWORD")
foreach ($key in $required) {
  if ([string]::IsNullOrWhiteSpace($config[$key])) { throw "Missing $key in .env.local" }
}

$ports = @{ platform = 8091; seat = 8092; approval = 8093; repair = 8094; gateway = 18171 }
$listeners = Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue
foreach ($entry in $ports.GetEnumerator()) {
  if ($listeners | Where-Object { $_.LocalPort -eq $entry.Value }) {
    throw "Port $($entry.Value) is already occupied. Use -ReuseCurrent or the existing verification launch manifest."
  }
}

$javaHome = $env:JAVA_HOME
$java = if ($javaHome) { Join-Path $javaHome "bin/java.exe" } else { (Get-Command java.exe -ErrorAction Stop).Source }
$javaVersion = (& $java -version 2>&1 | Select-Object -First 1)
if ($javaVersion -notmatch "21") { throw "Java 21 is required; found: $javaVersion" }

$jars = @{
  bootstrap = "backend/bootstrap/target/bootstrap-0.1.0-SNAPSHOT-exec.jar"
  seat = "backend/seat-service/target/seat-service-0.1.0-SNAPSHOT-exec.jar"
  approval = "backend/approval-service/target/approval-service-0.1.0-SNAPSHOT-exec.jar"
  repair = "backend/repair-service/target/repair-service-0.1.0-SNAPSHOT-exec.jar"
  platform = "backend/platform-service/target/platform-service-0.1.0-SNAPSHOT-exec.jar"
}
foreach ($key in $jars.Keys) {
  if (-not (Test-Path (Join-Path $root $jars[$key]))) {
    throw "Missing $key jar. Build once with: mvn -B -f backend/pom.xml package -DskipTests"
  }
}

$env:JAVA_HOME = $javaHome
$env:SPRING_PROFILES_ACTIVE = "local"
$env:SPRING_FLYWAY_ENABLED = "true"
$env:SERVER_ADDRESS = "127.0.0.1"
$env:CAMPUS_DB_URL = $config["CAMPUS_SMOKE_DB_URL"]
$env:CAMPUS_DB_USER = $config["CAMPUS_SMOKE_DB_USER"]
$env:CAMPUS_DB_PASSWORD = $config["CAMPUS_SMOKE_DB_PASSWORD"]
$env:CAMPUS_DEMO_PASSWORD = $config["CAMPUS_DEMO_PASSWORD"]
$env:CAMPUS_DEMO_INSTANT = "2026-12-07T01:00:00Z"
$env:CAMPUS_SMTP_HOST = "127.0.0.1"
$env:CAMPUS_SMTP_PORT = "1125"
$env:CAMPUS_SMTP_AUTH = "false"
$env:CAMPUS_SMTP_TLS = "false"
$env:CAMPUS_INTERNAL_TOKEN = [guid]::NewGuid().ToString("N") + [guid]::NewGuid().ToString("N")

$bootstrapLog = Join-Path $runDir "bootstrap.log"
& $java -jar (Join-Path $root $jars.bootstrap) *> $bootstrapLog
if ($LASTEXITCODE -ne 0) { throw "Flyway bootstrap failed; inspect $bootstrapLog" }
$env:SPRING_FLYWAY_ENABLED = "false"

$started = [ordered]@{
  isolated = $true
  reuseBackend = $false
  root = $root
  runDir = $runDir
  tokenFile = $null
  services = @()
  gateway = $null
  mailpit = $null
  createdFrontendEnv = $false
}

function Start-JavaService([string]$name, [int]$port, [hashtable]$extra) {
  $env:SERVER_PORT = [string]$port
  foreach ($key in "CAMPUS_SEAT_URL", "CAMPUS_APPROVAL_URL", "CAMPUS_REPAIR_URL") {
    Remove-Item ("Env:" + $key) -ErrorAction SilentlyContinue
  }
  foreach ($entry in $extra.GetEnumerator()) { Set-Item -Path ("Env:" + $entry.Key) -Value $entry.Value }
  $out = Join-Path $runDir "$name.out.log"
  $err = Join-Path $runDir "$name.err.log"
  $process = Start-Process -FilePath $java -ArgumentList @("-jar", (Join-Path $root $jars[$name])) `
    -WorkingDirectory $root -WindowStyle Hidden -RedirectStandardOutput $out -RedirectStandardError $err -PassThru
  if (-not (Wait-Http "http://127.0.0.1:$port/actuator/health/readiness" 90)) {
    throw "$name did not become ready; inspect $out and $err"
  }
  return [ordered]@{ name = $name; pid = $process.Id; startTime = (Get-ProcessStartTime $process); port = $port }
}

$started.services += Start-JavaService "seat" 8092 @{}
$started.services += Start-JavaService "approval" 8093 @{ CAMPUS_SEAT_URL = "http://127.0.0.1:8092" }
$started.services += Start-JavaService "repair" 8094 @{
  CAMPUS_SEAT_URL = "http://127.0.0.1:8092"
  CAMPUS_APPROVAL_URL = "http://127.0.0.1:8093"
}
$started.services += Start-JavaService "platform" 8091 @{
  CAMPUS_SEAT_URL = "http://127.0.0.1:8092"
  CAMPUS_APPROVAL_URL = "http://127.0.0.1:8093"
  CAMPUS_REPAIR_URL = "http://127.0.0.1:8094"
}

if ($StartMailpit -and -not (Test-Http "http://127.0.0.1:8125/api/v1/webui" 2)) {
  $mailpitExe = $env:CAMPUS_MAILPIT_EXE
  if ([string]::IsNullOrWhiteSpace($mailpitExe) -or -not (Test-Path $mailpitExe)) {
    throw "Mailpit is not running and CAMPUS_MAILPIT_EXE is not a valid executable."
  }
  $mailpitDb = Join-Path $runDir "mailpit.db"
  $mailpitOut = Join-Path $runDir "mailpit.out.log"
  $mailpitErr = Join-Path $runDir "mailpit.err.log"
  $mailpit = Start-Process -FilePath $mailpitExe -ArgumentList @(
    "--smtp", "127.0.0.1:1125",
    "--listen", "127.0.0.1:8125",
    "--database", $mailpitDb
  ) -WorkingDirectory $root -WindowStyle Hidden -RedirectStandardOutput $mailpitOut -RedirectStandardError $mailpitErr -PassThru
  if (-not (Wait-Http "http://127.0.0.1:8125/api/v1/webui" 20)) {
    throw "Mailpit did not become ready; inspect $mailpitOut and $mailpitErr"
  }
  $started.mailpit = [ordered]@{ pid = $mailpit.Id; startTime = (Get-ProcessStartTime $mailpit); port = 8125 }
}

$node = (Get-Command node.exe -ErrorAction Stop).Source
$gatewayOut = Join-Path $runDir "gateway.out.log"
$gatewayErr = Join-Path $runDir "gateway.err.log"
$gateway = Start-Process -FilePath $node -ArgumentList @((Join-Path $PSScriptRoot "gateway.js")) `
  -WorkingDirectory $root -WindowStyle Hidden -RedirectStandardOutput $gatewayOut -RedirectStandardError $gatewayErr -PassThru
if (-not (Wait-Http "http://127.0.0.1:18171/health" 20)) { throw "verification gateway did not become ready" }
$started.gateway = [ordered]@{ pid = $gateway.Id; startTime = (Get-ProcessStartTime $gateway); port = 18171 }
Save-State $StatePath $started
Write-Output "backend_ready=true state=$StatePath"
