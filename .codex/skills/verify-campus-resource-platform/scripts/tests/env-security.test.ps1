$ErrorActionPreference = "Stop"

$commonPath = Join-Path (Split-Path -Parent $PSScriptRoot) "common.ps1"
. $commonPath

$script:passed = 0
$script:failed = 0
$safeJdbcError = "Unsafe test JDBC URL. Expected jdbc:postgresql://127.0.0.1:5432/campus_smoke."
$safeJavaError = "Unable to parse Java major version."

function Write-Pass([string]$id) {
  $script:passed++
  Write-Output "PASS $id"
}

function Assert-JdbcAllowed {
  param(
    [string]$Id,
    [string]$Url,
    [string]$HostName,
    [int]$Port,
    [string]$DatabaseName
  )

  try {
    $result = Resolve-SafeTestJdbcUrl -JdbcUrl $Url
  } catch {
    $script:failed++
    throw "$Id expected success"
  }

  if ($result.Host -cne $HostName -or
      $result.Port -ne $Port -or
      $result.DatabaseName -cne $DatabaseName) {
    $script:failed++
    throw "$Id returned unexpected parsed values"
  }
  Write-Pass $Id
}

function Assert-JdbcRejected {
  param(
    [string]$Id,
    [string]$Url,
    [string[]]$ForbiddenMarkers = @()
  )

  $thrown = $false
  $message = ""
  try {
    Resolve-SafeTestJdbcUrl -JdbcUrl $Url | Out-Null
  } catch {
    $thrown = $true
    $message = $_.Exception.Message
  }

  if (-not $thrown) {
    $script:failed++
    throw "$Id expected fail-closed behavior"
  }
  if ($message -cne $safeJdbcError) {
    $script:failed++
    throw "$Id returned a non-sanitized error"
  }
  foreach ($marker in $ForbiddenMarkers) {
    if ($message.IndexOf($marker, [System.StringComparison]::Ordinal) -ge 0) {
      $script:failed++
      throw "$Id leaked a sensitive marker"
    }
  }
  Write-Pass $Id
}

function Assert-JavaMajor {
  param(
    [string]$Id,
    [string]$VersionInfo,
    [int]$Expected
  )

  try {
    $actual = Get-JavaMajorVersion -VersionInfo $VersionInfo
  } catch {
    $script:failed++
    throw "$Id expected success"
  }
  if ($actual -ne $Expected) {
    $script:failed++
    throw "$Id returned unexpected major version"
  }
  Write-Pass $Id
}

function Assert-JavaRejected {
  param(
    [string]$Id,
    [string]$VersionInfo,
    [string[]]$ForbiddenMarkers = @()
  )

  $thrown = $false
  $message = ""
  try {
    Get-JavaMajorVersion -VersionInfo $VersionInfo | Out-Null
  } catch {
    $thrown = $true
    $message = $_.Exception.Message
  }
  if (-not $thrown) {
    $script:failed++
    throw "$Id expected fail-closed behavior"
  }
  if ($message -cne $safeJavaError) {
    $script:failed++
    throw "$Id returned a non-sanitized Java error"
  }
  foreach ($marker in $ForbiddenMarkers) {
    if ($message.IndexOf($marker, [System.StringComparison]::Ordinal) -ge 0) {
      $script:failed++
      throw "$Id leaked a sensitive marker"
    }
  }
  Write-Pass $Id
}

Assert-JdbcAllowed `
  -Id "P-01" `
  -Url "jdbc:postgresql://127.0.0.1:5432/campus_smoke" `
  -HostName "127.0.0.1" `
  -Port 5432 `
  -DatabaseName "campus_smoke"

Assert-JavaMajor -Id "P-02a" -VersionInfo "Java 21.0.13.1" -Expected 21
Assert-JavaMajor -Id "P-02b" -VersionInfo "Java 17.0.21" -Expected 17
Assert-JavaMajor -Id "P-02c" -VersionInfo "Java 22" -Expected 22
Assert-JavaMajor -Id "P-02d" -VersionInfo 'openjdk version "21.0.13.1" 2026-11-17 LTS' -Expected 21
Assert-JavaMajor -Id "P-02e" -VersionInfo 'openjdk version "17.0.21" 2026-01-20' -Expected 17

Assert-JdbcRejected -Id "N-01" -Url "jdbc:postgresql://127.0.0.1:5432/campus"

Assert-JdbcRejected -Id "N-02a" -Url "jdbc:postgresql://127.0.0.1:5432/campus_test"
Assert-JdbcRejected -Id "N-02b" -Url "jdbc:postgresql://127.0.0.1:5432/postgres"
Assert-JdbcRejected -Id "N-02c" -Url "jdbc:postgresql://127.0.0.1:5432/campus_e2e"
Assert-JdbcRejected -Id "N-02d" -Url "jdbc:postgresql://127.0.0.1:5432/campus_unknown"

Assert-JdbcRejected -Id "N-03a" -Url "jdbc:postgresql://10.0.0.5:5432/campus_smoke"
Assert-JdbcRejected -Id "N-03b" -Url "jdbc:postgresql://db.example.com:5432/campus_smoke"
Assert-JdbcRejected -Id "N-03c" -Url "jdbc:postgresql://localhost:5432/campus_smoke"
Assert-JdbcRejected -Id "N-03d" -Url "jdbc:postgresql://127.0.0.1:5432,10.0.0.5:5432/campus_smoke"

Assert-JdbcRejected -Id "N-04a" -Url "postgresql://127.0.0.1:5432/campus_smoke"
Assert-JdbcRejected -Id "N-04b" -Url "jdbc:postgresql://127.0.0.1/campus_smoke"
Assert-JdbcRejected -Id "N-04c" -Url "jdbc:postgresql://127.0.0.1:/campus_smoke"
Assert-JdbcRejected -Id "N-04d" -Url "jdbc:postgresql://127.0.0.1:5432/campus_smoke?password=SECRET_QUERY" -ForbiddenMarkers @("SECRET_QUERY")
Assert-JdbcRejected -Id "N-04e" -Url "jdbc:postgresql://127.0.0.1:5432/campus_smoke#SECRET_FRAGMENT" -ForbiddenMarkers @("SECRET_FRAGMENT")
Assert-JdbcRejected -Id "N-04f" -Url "jdbc:postgresql://user:SECRET_USERINFO@127.0.0.1:5432/campus_smoke" -ForbiddenMarkers @("SECRET_USERINFO")

Assert-JdbcRejected -Id "N-05a" -Url "jdbc:postgresql://127.0.0.1:5432/"
Assert-JdbcRejected -Id "N-05b" -Url "jdbc:postgresql://127.0.0.1:5432/campus_smoke/extra"
Assert-JdbcRejected -Id "N-05c" -Url "jdbc:postgresql://127.0.0.1:5432/campus%5Fsmoke"
Assert-JdbcRejected -Id "N-05d" -Url "jdbc:postgresql://127.0.0.1:5432/campus_smoke/"

Assert-JavaRejected -Id "N-06" -VersionInfo "Java build 2021"

$longJavaMajor = "9" * 128
Assert-JavaRejected `
  -Id "N-07a" `
  -VersionInfo ("Java " + $longJavaMajor) `
  -ForbiddenMarkers @($longJavaMajor)
Assert-JavaRejected `
  -Id "N-07b" `
  -VersionInfo ('openjdk version "' + $longJavaMajor + '" 2026-11-17 LTS') `
  -ForbiddenMarkers @($longJavaMajor)

Assert-JavaRejected -Id "N-08a" -VersionInfo ("Java`n21")
Assert-JavaRejected -Id "N-08b" -VersionInfo ("Java`r`n21")

if ($script:failed -ne 0) {
  throw "Environment security tests failed."
}

Write-Output "SUMMARY passed=$($script:passed) failed=$($script:failed)"
