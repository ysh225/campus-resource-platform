$ErrorActionPreference = "Stop"
$scriptDir = Split-Path -Parent $PSScriptRoot
. (Join-Path $scriptDir "common.ps1")

$passed = 0
$failed = 0

function Assert-Test {
  param([string]$Name, [scriptblock]$Body)
  try {
    & $Body
    Write-Output "[PASS] $Name"
    $script:passed++
  } catch {
    Write-Output "[FAIL] $Name :: $($_.Exception.Message)"
    $script:failed++
  }
}

$proxyJs = Join-Path $scriptDir "fault-proxy.js"
$proxyPs1 = Join-Path $scriptDir "fault-proxy.ps1"
$node = (Get-Command node.exe -CommandType Application -ErrorAction Stop).Source
$repoRoot = Find-CampusRoot

Assert-Test "PROXY-01 rejects non-loopback seat upstream target" {
  $env = New-CampusSystemEnvironment -ExecutablePath $node
  $env["FAULT_PROXY_SEAT_PORT"] = "18192"
  $env["FAULT_PROXY_APPROVAL_PORT"] = "18193"
  $env["FAULT_PROXY_CONTROL_PORT"] = "18194"
  $env["FAULT_PROXY_SEAT_TARGET"] = "http://192.168.1.5:8092"
  $env["FAULT_PROXY_APPROVAL_TARGET"] = "http://127.0.0.1:8093"
  $env["FAULT_PROXY_CONTROL_TOKEN"] = "12345678901234567890123456789012"
  $res = Invoke-IsolatedProcess -FileName $node -Arguments (ConvertTo-WindowsCommandLineArgument $proxyJs) `
    -WorkingDirectory $repoRoot -Environment $env -TimeoutSeconds 10
  if ($res.ExitCode -eq 0) { throw "Expected non-zero exit for non-loopback target" }
}

Assert-Test "PROXY-02 rejects short control token" {
  $env = New-CampusSystemEnvironment -ExecutablePath $node
  $env["FAULT_PROXY_SEAT_PORT"] = "18192"
  $env["FAULT_PROXY_APPROVAL_PORT"] = "18193"
  $env["FAULT_PROXY_CONTROL_PORT"] = "18194"
  $env["FAULT_PROXY_SEAT_TARGET"] = "http://127.0.0.1:8092"
  $env["FAULT_PROXY_APPROVAL_TARGET"] = "http://127.0.0.1:8093"
  $env["FAULT_PROXY_CONTROL_TOKEN"] = "short"
  $res = Invoke-IsolatedProcess -FileName $node -Arguments (ConvertTo-WindowsCommandLineArgument $proxyJs) `
    -WorkingDirectory $repoRoot -Environment $env -TimeoutSeconds 10
  if ($res.ExitCode -eq 0) { throw "Expected non-zero exit for short control token" }
}

Assert-Test "PROXY-03 fault-proxy.ps1 refuses Enable without AllowFaultInjection" {
  $tmpState = Join-Path ([IO.Path]::GetTempPath()) ("fp-sec-" + [guid]::NewGuid().ToString("N") + ".json")
  $psExe = (Get-Command powershell.exe -CommandType Application -ErrorAction Stop).Source
  $psEnv = New-CampusSystemEnvironment -ExecutablePath $psExe
  $args = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + (ConvertTo-WindowsCommandLineArgument $proxyPs1) +
    " -Action Enable -Root " + (ConvertTo-WindowsCommandLineArgument $repoRoot) +
    " -StatePath " + (ConvertTo-WindowsCommandLineArgument $tmpState) +
    " -ExpectedRunId " + ([guid]::NewGuid().ToString("N")) + " -AllowDatabaseWrites"
  $res = Invoke-IsolatedProcess -FileName $psExe -Arguments $args -WorkingDirectory $repoRoot -Environment $psEnv -TimeoutSeconds 20
  if ($res.ExitCode -eq 0) { throw "Expected Enable without -AllowFaultInjection to fail" }
  if (($res.StdErr + $res.StdOut) -notmatch "AllowFaultInjection") { throw "Unexpected error output" }
}

Assert-Test "PROXY-04 fault-proxy.ps1 refuses Enable without AllowDatabaseWrites" {
  $tmpDir = Join-Path ([IO.Path]::GetTempPath()) ("fp-sec-dir-" + [guid]::NewGuid().ToString("N"))
  New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null
  try {
    $tmpState = Join-Path $tmpDir "state.json"
    $runId = [guid]::NewGuid().ToString("N")
    $target = Resolve-SafeTestJdbcUrl -JdbcUrl "jdbc:postgresql://127.0.0.1:5432/campus_smoke"
    $state = New-CampusRunState -Root $repoRoot -TargetDatabase $target -RunId $runId
    Save-CampusRunState -StatePath $tmpState -State $state -ExpectedRepoRoot $repoRoot
    $psExe = (Get-Command powershell.exe -CommandType Application -ErrorAction Stop).Source
    $psEnv = New-CampusSystemEnvironment -ExecutablePath $psExe
    $args = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + (ConvertTo-WindowsCommandLineArgument $proxyPs1) +
      " -Action Enable -Root " + (ConvertTo-WindowsCommandLineArgument $repoRoot) +
      " -StatePath " + (ConvertTo-WindowsCommandLineArgument $tmpState) +
      " -ExpectedRunId $runId -AllowFaultInjection"
    $res = Invoke-IsolatedProcess -FileName $psExe -Arguments $args -WorkingDirectory $repoRoot -Environment $psEnv -TimeoutSeconds 20
    if ($res.ExitCode -eq 0) { throw "Expected Enable without -AllowDatabaseWrites to fail" }
    if (($res.StdErr + $res.StdOut) -notmatch "AllowDatabaseWrites") { throw "Unexpected error output" }
  } finally {
    Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
  }
}

Assert-Test "PROXY-05 control API enforces token auth, rejects maxHits > 5, and sanitizes events" {
  $token = [guid]::NewGuid().ToString("N") + [guid]::NewGuid().ToString("N")
  $env = New-CampusSystemEnvironment -ExecutablePath $node
  $env["FAULT_PROXY_SEAT_PORT"] = "18192"
  $env["FAULT_PROXY_APPROVAL_PORT"] = "18193"
  $env["FAULT_PROXY_CONTROL_PORT"] = "18194"
  $env["FAULT_PROXY_SEAT_TARGET"] = "http://127.0.0.1:8092"
  $env["FAULT_PROXY_APPROVAL_TARGET"] = "http://127.0.0.1:8093"
  $env["FAULT_PROXY_CONTROL_TOKEN"] = $token
  $tmpDir = Join-Path ([IO.Path]::GetTempPath()) ("fp-live-" + [guid]::NewGuid().ToString("N"))
  New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null
  $runId = [guid]::NewGuid().ToString("N")
  $identity = $null
  try {
    $identity = Start-IsolatedDetachedProcess -FileName $node `
      -Arguments (ConvertTo-WindowsCommandLineArgument $proxyJs) `
      -WorkingDirectory $repoRoot -Environment $env `
      -OutputPath (Join-Path $tmpDir "out.log") -ErrorPath (Join-Path $tmpDir "err.log") `
      -RunId $runId -RepoRoot $repoRoot
    if (-not (Wait-SpringHealth "http://127.0.0.1:18194/health" 15)) {
      throw "Proxy health did not become UP"
    }
    # Unauthenticated control call must return 403
    $unauthStatus = 0
    try {
      Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:18194/rules" -Method Get -TimeoutSec 5 | Out-Null
    } catch {
      $unauthStatus = [int]$_.Exception.Response.StatusCode
    }
    if ($unauthStatus -ne 403) { throw "Expected 403 without token, got $unauthStatus" }

    # maxHits > 5 must be rejected (400)
    $badStatus = 0
    try {
      Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:18194/rules" -Method Post `
        -Headers @{ "X-Fault-Control-Token" = $token; "Content-Type" = "application/json" } `
        -Body '{"target":"seat","method":"PUT","pathIncludes":"abc","mode":"status_override","maxHits":99,"statusCode":503}' -TimeoutSec 5 | Out-Null
    } catch {
      $badStatus = [int]$_.Exception.Response.StatusCode
    }
    if ($badStatus -ne 400) { throw "Expected 400 for maxHits=99, got $badStatus" }

    # Valid rule with secret header sent through proxy must NOT leak header in /events
    Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:18194/rules" -Method Post `
      -Headers @{ "X-Fault-Control-Token" = $token; "Content-Type" = "application/json" } `
      -Body '{"target":"seat","method":"PUT","pathIncludes":"/internal/seat/rooms/r1/repairs/t1","mode":"status_override","maxHits":1,"statusCode":403}' -TimeoutSec 5 | Out-Null
    $injStatus = 0
    try {
      Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:18192/internal/seat/rooms/r1/repairs/t1?secret=SHOULD_STRIP" -Method Put `
        -Headers @{ "X-Campus-Service-Token" = "TOP_SECRET_MESH_TOKEN"; "Cookie" = "SESSION=SECRET_COOKIE" } `
        -Body '{}' -TimeoutSec 5 | Out-Null
    } catch {
      $injStatus = [int]$_.Exception.Response.StatusCode
    }
    if ($injStatus -ne 403) { throw "Expected 403 injected status, got $injStatus" }

    $evRaw = (Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:18194/events" -Method Get `
      -Headers @{ "X-Fault-Control-Token" = $token } -TimeoutSec 5).Content
    if ($evRaw -match "TOP_SECRET_MESH_TOKEN|SECRET_COOKIE|SHOULD_STRIP") {
      throw "Sensitive header or query string leaked into proxy events!"
    }
  } finally {
    if ($identity) {
      $target = Resolve-SafeTestJdbcUrl -JdbcUrl "jdbc:postgresql://127.0.0.1:5432/campus_smoke"
      $st = New-CampusRunState -Root $repoRoot -TargetDatabase $target -RunId $runId
      $st.processes = @(New-CampusRunProcessRecord -Identity $identity -Name "fault-proxy" -Role "fault-proxy" -Port 18194 -CommandLineMarker "test")
      [void](Stop-CampusOwnedProcessTree -State $st)
      Remove-CampusHandoffIdentityFile -Identity $identity
    }
    Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
  }
}

Write-Output "SUMMARY passed=$passed failed=$failed"
if ($failed -gt 0) { exit 1 }
exit 0
