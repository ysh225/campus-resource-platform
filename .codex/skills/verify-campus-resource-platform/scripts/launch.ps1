param(
  [switch]$ReuseCurrent,
  [switch]$NoVite,
  [switch]$StartMailpit
)

. (Join-Path $PSScriptRoot "common.ps1")

$root = Find-CampusRoot
$config = Read-CampusEnv $root
$stateDir = Join-Path ([System.IO.Path]::GetTempPath()) "campus-resource-platform-verify"
$statePath = Join-Path $stateDir "state.json"
New-Item -ItemType Directory -Force -Path $stateDir | Out-Null

$serviceUrls = @(
  "http://127.0.0.1:8091/actuator/health/readiness",
  "http://127.0.0.1:8092/actuator/health/readiness",
  "http://127.0.0.1:8093/actuator/health/readiness",
  "http://127.0.0.1:8094/actuator/health/readiness",
  "http://127.0.0.1:18171/health"
)
$backendReady = ($serviceUrls | ForEach-Object { Test-Http $_ 3 }) -notcontains $false

if ($ReuseCurrent) {
  if (-not $backendReady) { throw "The existing smoke stack is not ready. Start it or omit -ReuseCurrent." }
  $state = [ordered]@{
    isolated = $false
    reuseBackend = $true
    root = $root
    runDir = $stateDir
    tokenFile = $null
    services = @()
    gateway = $null
    mailpit = $null
    createdFrontendEnv = $false
  }
} else {
  if ($backendReady) {
    $state = [ordered]@{
      isolated = $false
      reuseBackend = $true
      root = $root
      runDir = $stateDir
      tokenFile = $null
      services = @()
      gateway = $null
      mailpit = $null
      createdFrontendEnv = $false
    }
  } else {
    & (Join-Path $PSScriptRoot "start-backend.ps1") -Root $root -StatePath $statePath -StartMailpit:$StartMailpit
    $state = Get-State $statePath
  }
}

if ($StartMailpit -and -not (Test-Http "http://127.0.0.1:8125/api/v1/webui" 2)) {
  throw "Mailpit is not ready. Start it with CAMPUS_MAILPIT_EXE or start the existing smoke Mailpit before launching."
}

if (-not $NoVite) {
  $viteUrl = "http://127.0.0.1:5176"
  if (-not (Test-Http $viteUrl 2)) {
    $listener = Get-NetTCPConnection -State Listen -LocalPort 5176 -ErrorAction SilentlyContinue
    if ($listener) { throw "Port 5176 is occupied by a process not started by this verification run." }
    $frontend = Join-Path $root "frontend"
    if (-not (Test-Path (Join-Path $frontend "node_modules"))) {
      throw "frontend/node_modules is missing. Run npm.cmd ci in frontend once; this helper does not install dependencies."
    }
    $envFile = Join-Path $frontend ".env.verification.local"
    $createdEnv = $false
    if (-not (Test-Path $envFile)) {
      Set-Content -Encoding utf8 -Path $envFile -Value "CAMPUS_API_URL=http://127.0.0.1:18171"
      $createdEnv = $true
    }
    $npm = (Get-Command npm.cmd -ErrorAction Stop).Source
    $viteOut = Join-Path $stateDir "vite.out.log"
    $viteErr = Join-Path $stateDir "vite.err.log"
    $vite = Start-Process -FilePath $npm -ArgumentList @("run", "dev", "--", "--mode", "verification", "--host", "127.0.0.1", "--port", "5176") `
      -WorkingDirectory $frontend -WindowStyle Hidden -RedirectStandardOutput $viteOut -RedirectStandardError $viteErr -PassThru
    if (-not (Wait-Http $viteUrl 30)) { throw "Vite did not become ready; inspect $viteOut and $viteErr" }
    $state | Add-Member -NotePropertyName vite -NotePropertyValue ([ordered]@{
      pid = $vite.Id
      startTime = (Get-ProcessStartTime $vite)
      port = 5176
      url = $viteUrl
    }) -Force
    $state.createdFrontendEnv = $createdEnv
  }
}

Save-State $statePath $state
Write-Output ([ordered]@{
  ready = $true
  state = $statePath
  frontend = "http://127.0.0.1:5176"
  gateway = "http://127.0.0.1:18171"
  mailpit = "http://127.0.0.1:8125"
  reuseBackend = $state.reuseBackend
} | ConvertTo-Json)
