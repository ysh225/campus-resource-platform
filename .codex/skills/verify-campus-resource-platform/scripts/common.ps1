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
