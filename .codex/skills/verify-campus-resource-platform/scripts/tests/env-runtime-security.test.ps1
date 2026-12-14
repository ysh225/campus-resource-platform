$ErrorActionPreference = "Stop"
. (Join-Path (Split-Path -Parent $PSScriptRoot) "common.ps1")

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

function Assert-KeySet([hashtable]$environment, [string[]]$expected, [string]$id) {
  $actual = @($environment.Keys | Sort-Object)
  $wanted = @($expected | Sort-Object)
  if (($actual -join "`n") -cne ($wanted -join "`n")) {
    throw "$id failed"
  }
}

$testRoot = Join-Path ([IO.Path]::GetTempPath()) ("campus-env-runtime-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $testRoot | Out-Null
try {
  $javaHome = Join-Path $testRoot "jdk-21"
  $javaBin = Join-Path $javaHome "bin"
  New-Item -ItemType Directory -Path $javaBin -Force | Out-Null
  $fakeJava = Join-Path $javaBin "java.exe"
  [IO.File]::WriteAllText($fakeJava, "")
  $fakePsql = Join-Path $testRoot "psql.exe"
  [IO.File]::WriteAllText($fakePsql, "")
  $fakeNode = Join-Path $testRoot "node.exe"
  [IO.File]::WriteAllText($fakeNode, "")
  $fakeMailpit = Join-Path $testRoot "mailpit.exe"
  [IO.File]::WriteAllText($fakeMailpit, "")

  $runner21 = {
    param($path)
    [pscustomobject]@{
      ProcessId = 1
      ExitCode = 0
      StdOut = ""
      StdErr = 'openjdk version "21.0.13.1" 2026-11-17 LTS'
    }
  }
  $java21 = Resolve-JavaExecutable -JavaHome $javaHome -VersionRunner $runner21
  Assert-Equal $java21.MajorVersion 21 "A-JAVA-21"
  Assert-Equal $java21.ExecutablePath ((Resolve-Path $fakeJava).Path) "A-JAVA-21-PATH"
  Pass "A-JAVA-21"

  $runner17 = {
    param($path)
    [pscustomobject]@{ ExitCode = 0; StdOut = ""; StdErr = 'openjdk version "17.0.21" 2026-01-01' }
  }
  $rejected = $false
  try { Resolve-JavaExecutable -JavaHome $javaHome -VersionRunner $runner17 | Out-Null } catch { $rejected = $true }
  Assert-Equal $rejected $true "A-JAVA-17"
  Pass "A-JAVA-17"

  $script:pathLookupCalls = 0
  $rejected = $false
  try {
    Resolve-JavaExecutable -JavaHome (Join-Path $testRoot "missing") `
      -PathLookup { $script:pathLookupCalls++; $fakeJava } `
      -VersionRunner $runner21 | Out-Null
  } catch {
    $rejected = $true
  }
  Assert-Equal $rejected $true "A-JAVA-HOME-INVALID"
  Assert-Equal $script:pathLookupCalls 0 "A-JAVA-HOME-NO-FALLBACK"
  Pass "A-JAVA-HOME-INVALID"

  $javaFromPath = Resolve-JavaExecutable -JavaHome "" `
    -PathLookup { $fakeJava } -VersionRunner $runner21
  Assert-Equal $javaFromPath.MajorVersion 21 "A-JAVA-PATH"
  Pass "A-JAVA-PATH"

  $rejected = $false
  $safePathError = $false
  try {
    Resolve-JavaExecutable -JavaHome "" -PathLookup { throw "SECRET_PATH_LOOKUP_MARKER" } | Out-Null
  } catch {
    $rejected = $true
    $safePathError = $_.Exception.Message -ceq "Java runtime check failed. Java 21 is required."
  }
  Assert-Equal $rejected $true "A-JAVA-PATH-MISSING"
  Assert-Equal $safePathError $true "A-JAVA-PATH-SANITIZED"
  Pass "A-JAVA-PATH-MISSING"

  $malformedRunner = {
    param($path)
    [pscustomobject]@{ ExitCode = 0; StdOut = "not a Java version"; StdErr = "" }
  }
  $rejected = $false
  try { Resolve-JavaExecutable -JavaHome $javaHome -VersionRunner $malformedRunner | Out-Null } catch { $rejected = $true }
  Assert-Equal $rejected $true "A-JAVA-MALFORMED"
  Pass "A-JAVA-MALFORMED"

  $nonzeroRunner = {
    param($path)
    [pscustomobject]@{ ExitCode = 1; StdOut = ""; StdErr = 'openjdk version "21.0.13.1"' }
  }
  $rejected = $false
  try { Resolve-JavaExecutable -JavaHome $javaHome -VersionRunner $nonzeroRunner | Out-Null } catch { $rejected = $true }
  Assert-Equal $rejected $true "A-JAVA-NONZERO"
  Pass "A-JAVA-NONZERO"

  $databaseUrl = "jdbc:postgresql://127.0.0.1:5432/campus_smoke"
  $systemKeys = @((New-CampusSystemEnvironment -ExecutablePath $fakeJava).Keys)
  $javaKeys = @($systemKeys + "JAVA_HOME")
  $dbKeys = @("CAMPUS_DB_URL", "CAMPUS_DB_USER", "CAMPUS_DB_PASSWORD")
  $serviceBase = @(
    $javaKeys +
    $dbKeys +
    "SPRING_PROFILES_ACTIVE",
    "SPRING_FLYWAY_ENABLED",
    "SERVER_ADDRESS",
    "SERVER_PORT",
    "CAMPUS_DEMO_INSTANT",
    "CAMPUS_INTERNAL_TOKEN"
  )

  $bootstrap = New-IsolatedProcessEnvironment -Role Bootstrap -ExecutablePath $fakeJava `
    -DatabaseUrl $databaseUrl -DatabaseUser "smoke_user" -DatabasePassword "SMOKE_PASSWORD" `
    -DemoPassword "DEMO_PASSWORD"
  Assert-KeySet $bootstrap @($javaKeys + $dbKeys + "SPRING_PROFILES_ACTIVE", "SPRING_FLYWAY_ENABLED", "CAMPUS_DEMO_PASSWORD") "A-BOOTSTRAP-KEYS"
  Assert-Equal $bootstrap["SPRING_FLYWAY_ENABLED"] "true" "A-BOOTSTRAP-FLYWAY"
  Pass "A-BOOTSTRAP-ENV"

  $seat = New-IsolatedProcessEnvironment -Role Seat -ExecutablePath $fakeJava `
    -DatabaseUrl $databaseUrl -DatabaseUser "smoke_user" -DatabasePassword "SMOKE_PASSWORD" `
    -DemoInstant "2026-12-07T01:00:00Z" -InternalToken "INTERNAL_TOKEN" -ServerPort 8092
  Assert-KeySet $seat $serviceBase "A-SEAT-KEYS"
  Assert-Equal $seat["SPRING_FLYWAY_ENABLED"] "false" "A-SEAT-FLYWAY"
  Pass "A-SEAT-ENV"

  $approval = New-IsolatedProcessEnvironment -Role Approval -ExecutablePath $fakeJava `
    -DatabaseUrl $databaseUrl -DatabaseUser "smoke_user" -DatabasePassword "SMOKE_PASSWORD" `
    -DemoInstant "2026-12-07T01:00:00Z" -InternalToken "INTERNAL_TOKEN" -ServerPort 8093 `
    -SeatUrl "http://127.0.0.1:8092"
  Assert-KeySet $approval @($serviceBase + "CAMPUS_SEAT_URL") "A-APPROVAL-KEYS"
  Pass "A-APPROVAL-ENV"

  $repair = New-IsolatedProcessEnvironment -Role Repair -ExecutablePath $fakeJava `
    -DatabaseUrl $databaseUrl -DatabaseUser "smoke_user" -DatabasePassword "SMOKE_PASSWORD" `
    -DemoInstant "2026-12-07T01:00:00Z" -InternalToken "INTERNAL_TOKEN" -ServerPort 8094 `
    -SeatUrl "http://127.0.0.1:8092" -ApprovalUrl "http://127.0.0.1:8093"
  Assert-KeySet $repair @($serviceBase + "CAMPUS_SEAT_URL", "CAMPUS_APPROVAL_URL") "A-REPAIR-KEYS"
  Pass "A-REPAIR-ENV"

  $platform = New-IsolatedProcessEnvironment -Role Platform -ExecutablePath $fakeJava `
    -DatabaseUrl $databaseUrl -DatabaseUser "smoke_user" -DatabasePassword "SMOKE_PASSWORD" `
    -DemoInstant "2026-12-07T01:00:00Z" -InternalToken "INTERNAL_TOKEN" -ServerPort 8091 `
    -SeatUrl "http://127.0.0.1:8092" -ApprovalUrl "http://127.0.0.1:8093" `
    -RepairUrl "http://127.0.0.1:8094" -SmtpHost "127.0.0.1" -SmtpPort 1125 `
    -SmtpAuth $false -SmtpTls $false
  Assert-KeySet $platform @(
    $serviceBase +
    "CAMPUS_SEAT_URL",
    "CAMPUS_APPROVAL_URL",
    "CAMPUS_REPAIR_URL",
    "CAMPUS_SMTP_HOST",
    "CAMPUS_SMTP_PORT",
    "CAMPUS_SMTP_AUTH",
    "CAMPUS_SMTP_TLS"
  ) "A-PLATFORM-KEYS"
  Pass "A-PLATFORM-ENV"

  $psqlEnvironment = New-IsolatedProcessEnvironment -Role Psql -ExecutablePath $fakePsql `
    -DatabasePassword "SMOKE_PASSWORD"
  Assert-KeySet $psqlEnvironment @(
    $systemKeys + "PGPASSWORD", "PGCONNECT_TIMEOUT", "PGPASSFILE", "PGSERVICEFILE", "PGSYSCONFDIR"
  ) "A-PSQL-KEYS"
  Assert-Equal $psqlEnvironment["PGPASSFILE"] "$($psqlEnvironment["SystemRoot"])\System32\NUL" "A-PSQL-PGPASSFILE"
  Assert-Equal $psqlEnvironment["PGSERVICEFILE"] "$($psqlEnvironment["SystemRoot"])\System32\NUL" "A-PSQL-PGSERVICEFILE"
  Assert-Equal $psqlEnvironment["PGSYSCONFDIR"] "$($psqlEnvironment["SystemRoot"])\System32" "A-PSQL-PGSYSCONFDIR"
  Pass "A-PSQL-ENV"

  $gateway = New-IsolatedProcessEnvironment -Role Gateway -ExecutablePath $fakeNode
  $gatewaySystemKeys = @((New-CampusSystemEnvironment -ExecutablePath $fakeNode).Keys)
  Assert-KeySet $gateway @($gatewaySystemKeys + "PLATFORM_PORT", "SEAT_PORT", "APPROVAL_PORT", "REPAIR_PORT", "GATEWAY_PORT") "A-GATEWAY-KEYS"
  Pass "A-GATEWAY-ENV"

  $mailpit = New-IsolatedProcessEnvironment -Role Mailpit -ExecutablePath $fakeMailpit
  $mailpitSystemKeys = @((New-CampusSystemEnvironment -ExecutablePath $fakeMailpit).Keys)
  Assert-KeySet $mailpit $mailpitSystemKeys "A-MAILPIT-KEYS"
  Pass "A-MAILPIT-ENV"

  $vite = New-IsolatedProcessEnvironment -Role Vite -ExecutablePath $fakeNode
  $viteSystemKeys = @((New-CampusSystemEnvironment -ExecutablePath $fakeNode).Keys)
  Assert-KeySet $vite @($viteSystemKeys + "CAMPUS_API_URL") "A-VITE-KEYS"
  Assert-Equal $vite["CAMPUS_API_URL"] "http://127.0.0.1:18171" "A-VITE-API"
  Pass "A-VITE-ENV"

  $forbidden = @(
    "CAMPUS_DB_HOST",
    "SPRING_DATASOURCE_URL",
    "SPRING_APPLICATION_JSON",
    "JAVA_TOOL_OPTIONS",
    "_JAVA_OPTIONS",
    "JDK_JAVA_OPTIONS",
    "CLASSPATH",
    "PGHOST",
    "PGDATABASE"
  )
  foreach ($key in $forbidden) {
    if ($seat.ContainsKey($key) -or $platform.ContainsKey($key) -or
        $bootstrap.ContainsKey($key) -or $psqlEnvironment.ContainsKey($key)) {
      throw "A-FORBIDDEN-KEYS failed"
    }
  }
  Pass "A-FORBIDDEN-KEYS"

  $oldSpring = $env:SPRING_DATASOURCE_URL
  $oldDatabase = $env:CAMPUS_DB_URL
  $oldPgHost = $env:PGHOST
  try {
    $env:SPRING_DATASOURCE_URL = "CALLER_MARKER"
    $env:CAMPUS_DB_URL = "CALLER_DB_MARKER"
    $env:PGHOST = "CALLER_PG_MARKER"
    $isolated = New-IsolatedProcessEnvironment -Role Seat -ExecutablePath $fakeJava `
      -DatabaseUrl $databaseUrl -DatabaseUser "smoke_user" -DatabasePassword "SMOKE_PASSWORD" `
      -DemoInstant "2026-12-07T01:00:00Z" -InternalToken "INTERNAL_TOKEN" -ServerPort 8092
    Assert-Equal $env:SPRING_DATASOURCE_URL "CALLER_MARKER" "A-CALLER-SPRING"
    Assert-Equal $env:CAMPUS_DB_URL "CALLER_DB_MARKER" "A-CALLER-DB"
    Assert-Equal $env:PGHOST "CALLER_PG_MARKER" "A-CALLER-PG"
    if ($isolated.ContainsKey("SPRING_DATASOURCE_URL") -or $isolated.ContainsKey("PGHOST")) {
      throw "A-CALLER-ISOLATION failed"
    }
  } finally {
    if ($null -eq $oldSpring) { Remove-Item Env:SPRING_DATASOURCE_URL -ErrorAction SilentlyContinue } else { $env:SPRING_DATASOURCE_URL = $oldSpring }
    if ($null -eq $oldDatabase) { Remove-Item Env:CAMPUS_DB_URL -ErrorAction SilentlyContinue } else { $env:CAMPUS_DB_URL = $oldDatabase }
    if ($null -eq $oldPgHost) { Remove-Item Env:PGHOST -ErrorAction SilentlyContinue } else { $env:PGHOST = $oldPgHost }
  }
  Pass "A-CALLER-ISOLATION"

  Assert-Equal (ConvertTo-WindowsCommandLineArgument "") '""' "A-QUOTE-EMPTY"
  Assert-Equal (ConvertTo-WindowsCommandLineArgument "plain") "plain" "A-QUOTE-PLAIN"
  Assert-Equal (ConvertTo-WindowsCommandLineArgument "C:\中文 路径\file.jar") '"C:\中文 路径\file.jar"' "A-QUOTE-CJK"
  Assert-Equal (ConvertTo-WindowsCommandLineArgument 'say "hi"') '"say \"hi\""' "A-QUOTE-INNER"
  Assert-Equal (ConvertTo-WindowsCommandLineArgument "C:\trailing\") "C:\trailing\" "A-QUOTE-TRAILING"
  Assert-Equal (ConvertTo-WindowsCommandLineArgument "C:\中文 目录\") '"C:\中文 目录\\"' "A-QUOTE-SPACE-TRAILING"
  Pass "A-ARGUMENT-QUOTING"

  $startInfo = New-IsolatedProcessStartInfo -FileName $fakeJava -Arguments "-version" `
    -WorkingDirectory $testRoot -Environment $seat
  Assert-Equal $startInfo.UseShellExecute $false "A-PSI-SHELL"
  Assert-Equal $startInfo.CreateNoWindow $true "A-PSI-WINDOW"
  Assert-Equal $startInfo.EnvironmentVariables.Count $seat.Count "A-PSI-ENV-COUNT"
  if ($startInfo | Get-Member -Name ArgumentList -ErrorAction SilentlyContinue) {
    throw "A-PSI-ARGUMENTLIST failed"
  }
  Pass "A-PROCESS-START-INFO"

  $launcherText = Get-Content -Raw -Encoding utf8 `
    (Join-Path (Split-Path -Parent $PSScriptRoot) "start-isolated-child.ps1")
  $removeIndex = $launcherText.IndexOf("Remove-Item", [System.StringComparison]::Ordinal)
  $startIndex = $launcherText.IndexOf("[CampusProcessOwnership]::StartSuspended", [System.StringComparison]::Ordinal)
  if ($removeIndex -lt 0 -or $startIndex -le $removeIndex -or
      $launcherText.IndexOf("CAMPUS_DB_PASSWORD", [System.StringComparison]::Ordinal) -ge 0 -or
      $launcherText.IndexOf("CAMPUS_INTERNAL_TOKEN", [System.StringComparison]::Ordinal) -ge 0) {
    throw "A-LAUNCHER-METADATA failed"
  }
  Pass "A-LAUNCHER-METADATA"

  $injected = Invoke-IsolatedProcess -FileName $fakeJava -Arguments "-version" `
    -WorkingDirectory $testRoot -Environment $seat -ProcessExecutor {
      param($spec)
      [pscustomobject]@{ ProcessId = 42; ExitCode = 0; StdOut = "ok"; StdErr = "" }
    }
  Assert-Equal $injected.ProcessId 42 "A-PROCESS-EXECUTOR"
  Pass "A-PROCESS-EXECUTOR"

  Write-Output "SUMMARY passed=$($script:passed) failed=0"
} finally {
  $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
  $resolvedTestRoot = [IO.Path]::GetFullPath($testRoot)
  if ($resolvedTestRoot.StartsWith($tempRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
    Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force -ErrorAction SilentlyContinue
  }
}
