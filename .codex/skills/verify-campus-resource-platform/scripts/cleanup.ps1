param(
  [string[]]$Sessions = @()
)

. (Join-Path $PSScriptRoot "common.ps1")

$root = Find-CampusRoot
$statePath = Join-Path (Join-Path ([System.IO.Path]::GetTempPath()) "campus-resource-platform-verify") "state.json"
$state = Get-State $statePath

function Stop-Owned($entry, [string]$label) {
  if (-not $entry -or -not $entry.pid) { return }
  $process = Get-Process -Id ([int]$entry.pid) -ErrorAction SilentlyContinue
  if (-not $process) { Write-Output "skip_missing=$label pid=$($entry.pid)"; return }
  $actual = Get-ProcessStartTime $process
  if ($entry.startTime -and $actual -and $actual -ne $entry.startTime) {
    throw "Refusing to stop reused PID $($entry.pid) for ${label}: start time no longer matches the launch manifest."
  }
  & taskkill.exe /PID ([string]$entry.pid) /T /F | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "Failed to stop $label PID $($entry.pid)" }
  Write-Output "stopped=$label pid=$($entry.pid)"
}

if ($state) {
  if ($state.vite) { Stop-Owned $state.vite "vite" }
  if (-not $state.reuseBackend) {
    if ($state.mailpit) { Stop-Owned $state.mailpit "mailpit" }
    if ($state.gateway) { Stop-Owned $state.gateway "gateway" }
    foreach ($service in @($state.services)) { Stop-Owned $service $service.name }
  }
}

foreach ($session in $Sessions) {
  if ($session) {
    & cmd /c playwright-cli.cmd "-s=$session" close | Out-Null
    Start-Sleep -Milliseconds 250
    Write-Output "closed_session=$session"
  }
}

if (Test-Path $statePath) {
  Remove-Item -LiteralPath $statePath -Force
  Write-Output "removed_state=$statePath"
}
Write-Output "evidence_preserved=true"
