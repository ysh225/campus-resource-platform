param(
  [string]$Root,
  [Parameter(Mandatory = $true)]
  [string]$StatePath,
  [switch]$StartMailpit,
  [switch]$AllowDatabaseWrites
)

. (Join-Path $PSScriptRoot "common.ps1")

$root = if ($Root) { (Resolve-Path $Root).Path } else { Find-CampusRoot }
$StatePath = [IO.Path]::GetFullPath($StatePath)
$allowedKeys = @(
  "CAMPUS_SMOKE_DB_URL",
  "CAMPUS_SMOKE_DB_USER",
  "CAMPUS_SMOKE_DB_PASSWORD",
  "CAMPUS_DEMO_PASSWORD"
)
$config = Read-CampusEnvValues -Root $root -AllowedKeys $allowedKeys -RequiredKeys $allowedKeys
$target = Resolve-SafeTestJdbcUrl -JdbcUrl $config["CAMPUS_SMOKE_DB_URL"]
Assert-DatabaseWriteAuthorization -AllowDatabaseWrites:$AllowDatabaseWrites

$javaRuntime = Resolve-JavaExecutable
$psql = if ($env:CAMPUS_PSQL) {
  if (Test-Path -LiteralPath $env:CAMPUS_PSQL -PathType Leaf) {
    (Resolve-Path $env:CAMPUS_PSQL).Path
  } else {
    throw "The configured psql executable is invalid."
  }
} else {
  $command = Get-Command psql.exe -CommandType Application -ErrorAction SilentlyContinue
  if ($command) { $command.Source } else { throw "psql.exe is required for database identity verification." }
}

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
$psqlResult = Invoke-IsolatedProcess -FileName $psql -Arguments $psqlArguments `
  -WorkingDirectory $root -Environment $psqlEnvironment -TimeoutSeconds 10
Test-DatabaseIdentity -ProcessResult $psqlResult -ExpectedHost $target.Host `
  -ExpectedPort $target.Port -ExpectedDatabase $target.DatabaseName | Out-Null

$ports = @{
  platform = 8091
  seat = 8092
  approval = 8093
  repair = 8094
  gateway = 18171
}
Assert-BackendPortsBindable -Ports @(8091, 8092, 8093, 8094, 18171)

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

$runDir = Split-Path -Parent $StatePath
if ([string]::IsNullOrWhiteSpace($runDir)) {
  throw "StatePath must include a parent directory."
}
$databaseUrl = "jdbc:postgresql://$($target.Host):$($target.Port)/$($target.DatabaseName)"
$demoInstant = "2026-12-07T01:00:00Z"
$internalToken = [guid]::NewGuid().ToString("N") + [guid]::NewGuid().ToString("N")
$seatUrl = "http://127.0.0.1:8092"
$approvalUrl = "http://127.0.0.1:8093"
$repairUrl = "http://127.0.0.1:8094"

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
$ownedProcesses = @()

function Start-JavaService([string]$name, [int]$port, [string]$role) {
  $environment = New-IsolatedProcessEnvironment -Role $role `
    -ExecutablePath $javaRuntime.ExecutablePath `
    -DatabaseUrl $databaseUrl `
    -DatabaseUser $config["CAMPUS_SMOKE_DB_USER"] `
    -DatabasePassword $config["CAMPUS_SMOKE_DB_PASSWORD"] `
    -DemoInstant $demoInstant `
    -InternalToken $internalToken `
    -ServerPort $port `
    -SeatUrl $seatUrl `
    -ApprovalUrl $approvalUrl `
    -RepairUrl $repairUrl `
    -SmtpHost "127.0.0.1" `
    -SmtpPort 1125 `
    -SmtpAuth $false `
    -SmtpTls $false
  $arguments = "-jar " + (ConvertTo-WindowsCommandLineArgument (Join-Path $root $jars[$name]))
  $out = Join-Path $runDir "$name.out.log"
  $err = Join-Path $runDir "$name.err.log"
  $identity = Start-IsolatedDetachedProcess -FileName $javaRuntime.ExecutablePath `
    -Arguments $arguments -WorkingDirectory $root -Environment $environment `
    -OutputPath $out -ErrorPath $err
  if (-not (Test-ProcessIdentity -Identity $identity)) {
    throw "$name process identity could not be verified after launch."
  }
  return $identity
}

try {
  New-Item -ItemType Directory -Force -Path $runDir | Out-Null

  $bootstrapEnvironment = New-IsolatedProcessEnvironment -Role Bootstrap `
    -ExecutablePath $javaRuntime.ExecutablePath `
    -DatabaseUrl $databaseUrl `
    -DatabaseUser $config["CAMPUS_SMOKE_DB_USER"] `
    -DatabasePassword $config["CAMPUS_SMOKE_DB_PASSWORD"] `
    -DemoPassword $config["CAMPUS_DEMO_PASSWORD"]
  $bootstrapArguments = "-jar " + (ConvertTo-WindowsCommandLineArgument (Join-Path $root $jars.bootstrap))
  $bootstrapResult = Invoke-IsolatedProcess -FileName $javaRuntime.ExecutablePath `
    -Arguments $bootstrapArguments -WorkingDirectory $root -Environment $bootstrapEnvironment `
    -TimeoutSeconds 180
  $bootstrapLog = Join-Path $runDir "bootstrap.log"
  [IO.File]::WriteAllText(
    $bootstrapLog,
    ([string]$bootstrapResult.StdOut) + ([string]$bootstrapResult.StdErr),
    [Text.UTF8Encoding]::new($false)
  )
  if ($bootstrapResult.ExitCode -ne 0) {
    throw "Flyway bootstrap failed; inspect $bootstrapLog"
  }

  Save-State $StatePath $started

  $seat = Start-JavaService "seat" 8092 "Seat"
  $ownedProcesses += $seat
  $started.services += [ordered]@{ name = "seat"; pid = $seat.pid; startTime = $seat.startTimeUtc; port = 8092 }
  Save-State $StatePath $started
  if (-not (Wait-SpringHealth "http://127.0.0.1:8092/actuator/health/readiness" 90)) {
    throw "seat did not become ready; inspect the service logs."
  }

  $approval = Start-JavaService "approval" 8093 "Approval"
  $ownedProcesses += $approval
  $started.services += [ordered]@{ name = "approval"; pid = $approval.pid; startTime = $approval.startTimeUtc; port = 8093 }
  Save-State $StatePath $started
  if (-not (Wait-SpringHealth "http://127.0.0.1:8093/actuator/health/readiness" 90)) {
    throw "approval did not become ready; inspect the service logs."
  }

  $repair = Start-JavaService "repair" 8094 "Repair"
  $ownedProcesses += $repair
  $started.services += [ordered]@{ name = "repair"; pid = $repair.pid; startTime = $repair.startTimeUtc; port = 8094 }
  Save-State $StatePath $started
  if (-not (Wait-SpringHealth "http://127.0.0.1:8094/actuator/health/readiness" 90)) {
    throw "repair did not become ready; inspect the service logs."
  }

  $platform = Start-JavaService "platform" 8091 "Platform"
  $ownedProcesses += $platform
  $started.services += [ordered]@{ name = "platform"; pid = $platform.pid; startTime = $platform.startTimeUtc; port = 8091 }
  Save-State $StatePath $started
  if (-not (Wait-SpringHealth "http://127.0.0.1:8091/actuator/health/readiness" 90)) {
    throw "platform did not become ready; inspect the service logs."
  }

  if ($StartMailpit -and -not (Test-Http "http://127.0.0.1:8125/api/v1/webui" 2)) {
    $mailpitExe = $env:CAMPUS_MAILPIT_EXE
    if ([string]::IsNullOrWhiteSpace($mailpitExe) -or -not (Test-Path $mailpitExe -PathType Leaf)) {
      throw "Mailpit is not running and CAMPUS_MAILPIT_EXE is not a valid executable."
    }
    $mailpitEnvironment = New-IsolatedProcessEnvironment -Role Mailpit -ExecutablePath $mailpitExe
    $mailpitArguments = @(
      "--smtp", "127.0.0.1:1125",
      "--listen", "127.0.0.1:8125",
      "--database", (ConvertTo-WindowsCommandLineArgument (Join-Path $runDir "mailpit.db"))
    ) -join " "
    $mailpit = Start-IsolatedDetachedProcess -FileName $mailpitExe -Arguments $mailpitArguments `
      -WorkingDirectory $root -Environment $mailpitEnvironment `
      -OutputPath (Join-Path $runDir "mailpit.out.log") `
      -ErrorPath (Join-Path $runDir "mailpit.err.log")
    $ownedProcesses += $mailpit
    $started.mailpit = [ordered]@{
      pid = $mailpit.pid
      startTime = $mailpit.startTimeUtc
      port = 8125
    }
    Save-State $StatePath $started
    if (-not (Wait-Http "http://127.0.0.1:8125/api/v1/webui" 20)) {
      throw "Mailpit did not become ready."
    }
  }

  $node = (Get-Command node.exe -CommandType Application -ErrorAction Stop).Source
  $gatewayEnvironment = New-IsolatedProcessEnvironment -Role Gateway -ExecutablePath $node
  $gatewayArguments = ConvertTo-WindowsCommandLineArgument (Join-Path $PSScriptRoot "gateway.js")
  $gateway = Start-IsolatedDetachedProcess -FileName $node -Arguments $gatewayArguments `
    -WorkingDirectory $root -Environment $gatewayEnvironment `
    -OutputPath (Join-Path $runDir "gateway.out.log") `
    -ErrorPath (Join-Path $runDir "gateway.err.log")
  $ownedProcesses += $gateway
  $started.gateway = [ordered]@{
    pid = $gateway.pid
    startTime = $gateway.startTimeUtc
    port = 18171
  }
  Save-State $StatePath $started
  if (-not (Wait-SpringHealth "http://127.0.0.1:18171/health" 20)) {
    throw "Verification gateway did not become ready."
  }

  Save-State $StatePath $started
  Write-Output "backend_ready=true state=$StatePath"
} catch {
  $startupFailure = $_
  $rollback = Invoke-OwnedStartupRollback -StatePath $StatePath -Identities $ownedProcesses
  if (-not $rollback.Succeeded) {
    throw "Backend startup failed and owned process rollback could not be verified."
  }
  throw $startupFailure
}
