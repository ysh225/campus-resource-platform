param(
  [string]$Label = "run",
  [string]$EvidenceRoot
)

$ErrorActionPreference = "Stop"
$root = (Get-Location).Path
if (-not (Test-Path (Join-Path $root "frontend/package.json"))) {
  throw "Run this helper from the campus-resource-platform repository root."
}

$runId = (Get-Date).ToUniversalTime().ToString("yyyyMMddTHHmmssZ")
if ([string]::IsNullOrWhiteSpace($EvidenceRoot)) {
  $candidate = Join-Path $root "docs/m3-current-state-2026-12-10/verification-runs"
  & git check-ignore -q $candidate
  if ($LASTEXITCODE -eq 0) {
    $base = $candidate
  } else {
    $base = Join-Path ([System.IO.Path]::GetTempPath()) "campus-resource-platform-verify/evidence"
  }
} else {
  $base = $EvidenceRoot
}
$run = Join-Path $base ("{0}-{1}" -f $runId, ($Label -replace "[^A-Za-z0-9._-]", "-"))
foreach ($sub in @("snapshots", "screenshots", "network", "console", "database", "mail", "notes")) {
  New-Item -ItemType Directory -Force -Path (Join-Path $run $sub) | Out-Null
}

$head = (& git rev-parse HEAD).Trim()
$metadata = [ordered]@{
  runId = $runId
  label = $Label
  commit = $head
  createdAt = (Get-Date).ToString("o")
  database = "campus_smoke"
  frontend = "http://127.0.0.1:5176"
  gateway = "http://127.0.0.1:18171"
  mailpit = "http://127.0.0.1:8125"
  evidenceRoot = $base
}
$metadata | ConvertTo-Json | Set-Content -Encoding utf8 (Join-Path $run "metadata.json")
Write-Output $run
