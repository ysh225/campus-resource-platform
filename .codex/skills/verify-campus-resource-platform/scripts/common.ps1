$ErrorActionPreference = "Stop"

function Find-CampusRoot {
  $candidate = (Get-Location).Path
  while ($candidate) {
    if ((Test-Path (Join-Path $candidate "frontend/package.json")) -and
        (Test-Path (Join-Path $candidate "backend/pom.xml"))) {
      return $candidate
    }
    $parent = Split-Path -Parent $candidate
    if (-not $parent -or $parent -eq $candidate) { break }
    $candidate = $parent
  }
  throw "Run this helper from the campus-resource-platform repository, or set the working directory to its root."
}

function Read-CampusEnv([string]$root) {
  $path = Join-Path $root ".env.local"
  if (-not (Test-Path $path)) {
    throw "Missing ignored environment file: $path"
  }
  $values = @{}
  Get-Content -Encoding utf8 $path | ForEach-Object {
    if ($_ -match "^\s*([^#][^=]*)=(.*)$") {
      $values[$matches[1].Trim()] = $matches[2]
    }
  }
  return $values
}

function Resolve-SafeTestJdbcUrl {
  param(
    [Parameter(Mandatory = $true)]
    [AllowNull()]
    [AllowEmptyString()]
    [string]$JdbcUrl
  )

  $safeError = "Unsafe test JDBC URL. Expected jdbc:postgresql://127.0.0.1:5432/campus_smoke."
  $prefix = "jdbc:postgresql://"

  if ([string]::IsNullOrEmpty($JdbcUrl) -or
      -not $JdbcUrl.StartsWith($prefix, [System.StringComparison]::Ordinal)) {
    throw $safeError
  }

  $remainder = $JdbcUrl.Substring($prefix.Length)
  if ($remainder.Contains("?") -or
      $remainder.Contains("#") -or
      $remainder.Contains("@") -or
      $remainder.Contains(",") -or
      $remainder.Contains("%") -or
      $remainder.Contains("\")) {
    throw $safeError
  }

  $match = [regex]::Match(
    $remainder,
    '\A(?<host>[^:/?#@,%\\]+):(?<port>[0-9]+)/(?<database>[^/?#]+)\z',
    [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
  )
  if (-not $match.Success) {
    throw $safeError
  }

  $hostName = $match.Groups["host"].Value
  $portText = $match.Groups["port"].Value
  $databaseName = $match.Groups["database"].Value
  if ($hostName -cne "127.0.0.1" -or
      $portText -cne "5432" -or
      $databaseName -cne "campus_smoke") {
    throw $safeError
  }

  return [pscustomobject]@{
    Host = $hostName
    Port = [int]$portText
    DatabaseName = $databaseName
  }
}

function Get-JavaMajorVersion {
  param(
    [Parameter(Mandatory = $true)]
    [AllowNull()]
    [AllowEmptyString()]
    [string]$VersionInfo
  )

  $safeError = "Unable to parse Java major version."
  if ([string]::IsNullOrWhiteSpace($VersionInfo)) {
    throw $safeError
  }
  if ($VersionInfo.IndexOf([char]13) -ge 0 -or $VersionInfo.IndexOf([char]10) -ge 0) {
    throw $safeError
  }

  $options = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor
    [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
  $plainMatch = [regex]::Match(
    $VersionInfo.Trim(),
    '\A(?:Java[ \t]+)?(?<major>[1-9][0-9]{0,2})(?:\.(?:0|[1-9][0-9]*))*\z',
    $options
  )
  $majorText = $null
  if ($plainMatch.Success) {
    $majorText = $plainMatch.Groups["major"].Value
  }

  if ($null -eq $majorText) {
    $runtimeMatch = [regex]::Match(
      $VersionInfo.Trim(),
      '\A(?:openjdk|java)[ \t]+version[ \t]+"(?<major>[1-9][0-9]{0,2})(?:\.(?:0|[1-9][0-9]*))*(?:_[0-9]+)?"(?:[ \t]+.*)?\z',
      $options
    )
    if ($runtimeMatch.Success) {
      $majorText = $runtimeMatch.Groups["major"].Value
    }
  }

  if ($null -eq $majorText) {
    throw $safeError
  }

  $majorVersion = 0
  if (-not [int]::TryParse($majorText, [ref]$majorVersion)) {
    throw $safeError
  }
  return $majorVersion
}

function Test-Http([string]$url, [int]$timeout = 3) {
  try {
    $response = Invoke-WebRequest -UseBasicParsing -Uri $url -TimeoutSec $timeout
    return [int]$response.StatusCode -ge 200 -and [int]$response.StatusCode -lt 300
  } catch {
    return $false
  }
}

function Wait-Http([string]$url, [int]$seconds = 60) {
  $deadline = (Get-Date).AddSeconds($seconds)
  while ((Get-Date) -lt $deadline) {
    if (Test-Http $url 2) { return $true }
    Start-Sleep -Milliseconds 500
  }
  return $false
}

function Get-ProcessStartTime($process) {
  try { return $process.StartTime.ToUniversalTime().ToString("o") } catch { return $null }
}

function Get-State([string]$path) {
  if (Test-Path $path) {
    return Get-Content -Raw -Encoding utf8 $path | ConvertFrom-Json
  }
  return $null
}

function Save-State([string]$path, $state) {
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
  $state | ConvertTo-Json -Depth 8 | Set-Content -Encoding utf8 $path
}
