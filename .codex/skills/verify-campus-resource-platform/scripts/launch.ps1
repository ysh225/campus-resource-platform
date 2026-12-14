param(
  [switch]$ReuseCurrent,
  [switch]$NoVite,
  [switch]$StartMailpit,
  [switch]$AllowDatabaseWrites,
  [string]$Root,
  [string]$StatePath,
  [string]$BackendScriptPath,
  [int[]]$BackendPorts = @(8091, 8092, 8093, 8094, 18171),
  [int]$ViteReadyTimeoutSeconds = 30,
  [string]$RunId
)

. (Join-Path $PSScriptRoot "common.ps1")

if ($ReuseCurrent) {
  Assert-BackendReuseDisabled
}
Assert-DatabaseWriteAuthorization -AllowDatabaseWrites:$AllowDatabaseWrites

$root = if ($Root) { (Resolve-Path $Root).Path } else { Find-CampusRoot }
$statePath = if ($StatePath) {
  [IO.Path]::GetFullPath($StatePath)
} else {
  Get-CampusDefaultStatePath -Root $root
}
$stateDir = Split-Path -Parent $statePath
if ([string]::IsNullOrWhiteSpace($stateDir)) {
  throw "StatePath must include a parent directory."
}

$parsedRunId = [guid]::Empty
if ([string]::IsNullOrWhiteSpace($RunId)) {
  $RunId = [guid]::NewGuid().ToString("N")
} elseif (-not [guid]::TryParse($RunId, [ref]$parsedRunId)) {
  throw "Invalid verification run identifier."
} else {
  $RunId = $parsedRunId.ToString("N")
}

$runLock = $null
$state = $null
$launchIdentities = @()
try {
$runLock = Enter-CampusRunLock -Root $root
Assert-CampusStatePathAvailable -StatePath $statePath

$vitePrerequisites = $null
if (-not $NoVite) {
  $vitePrerequisites = Resolve-ViteLaunchPrerequisites -Root $root
  Assert-VitePortAvailable -Probe
}

$defaultBackendPorts = @(8091, 8092, 8093, 8094, 18171)
if ($null -eq $BackendPorts -or $BackendPorts.Count -eq 0) {
  throw "BackendPorts must not be empty."
}
$usingCustomPorts = (($BackendPorts -join ",") -cne ($defaultBackendPorts -join ","))
if ($usingCustomPorts -and [string]::IsNullOrWhiteSpace($BackendScriptPath)) {
  throw "Custom BackendPorts require an explicit BackendScriptPath."
}
Assert-BackendPortsBindable -Ports $BackendPorts

$backendScript = if ($BackendScriptPath) {
  if (-not (Test-Path -LiteralPath $BackendScriptPath -PathType Leaf)) {
    throw "Missing backend launch script."
  }
  (Resolve-Path -LiteralPath $BackendScriptPath).Path
} else {
  Join-Path $PSScriptRoot "start-backend.ps1"
}

New-Item -ItemType Directory -Force -Path $stateDir | Out-Null
& $backendScript -Root $root -StatePath $statePath -RunId $RunId `
  -StartMailpit:$StartMailpit -AllowDatabaseWrites:$AllowDatabaseWrites
$state = Read-CampusRunState -StatePath $statePath -ExpectedRepoRoot $root
if (-not $state) {
  throw "Backend launch did not create a state manifest."
}
if ([string]$state.runId -cne $RunId) {
  throw "Backend launch returned a state manifest for another run."
}

$vite = $null
  if ($StartMailpit -and -not (Test-Http "http://127.0.0.1:8125/api/v1/webui" 2)) {
    throw "Mailpit is not ready. Start it with CAMPUS_MAILPIT_EXE or start the existing smoke Mailpit before launching."
  }

  if (-not $NoVite) {
    $viteUrl = "http://127.0.0.1:5176"
    $viteEnvironment = New-IsolatedProcessEnvironment -Role Vite -ExecutablePath $vitePrerequisites.NodePath
    $viteArguments = @(
      (ConvertTo-WindowsCommandLineArgument $vitePrerequisites.ViteScriptPath),
      "--mode", (ConvertTo-WindowsCommandLineArgument "verification"),
      "--host", "127.0.0.1",
      "--port", "5176"
    ) -join " "
    $viteOut = Join-Path $stateDir "vite.out.log"
    $viteErr = Join-Path $stateDir "vite.err.log"
    $vite = Start-IsolatedDetachedProcess -FileName $vitePrerequisites.NodePath -Arguments $viteArguments `
      -WorkingDirectory $vitePrerequisites.FrontendDirectory -Environment $viteEnvironment `
      -OutputPath $viteOut -ErrorPath $viteErr -RunId $RunId -RepoRoot $root
    $launchIdentities += $vite
    $viteRecord = New-CampusRunProcessRecord -Identity $vite -Name "vite" -Role "vite" `
      -Port 5176 -CommandLineMarker "vite.js runId=$RunId"
    $state.processes = @($state.processes) + $viteRecord
    Save-CampusRunState -StatePath $statePath -State $state -ExpectedRepoRoot $root
    Remove-CampusHandoffIdentityFile -Identity $vite
    if (-not (Wait-Http $viteUrl $ViteReadyTimeoutSeconds)) {
      throw "Vite did not become ready; inspect $viteOut and $viteErr"
    }
  }

  Save-CampusRunState -StatePath $statePath -State $state -ExpectedRepoRoot $root
} catch {
  $launchFailure = $_
  if ($state) {
    try {
      $rollback = Invoke-CampusStartupRollback -StatePath $statePath -State $state -Identities $launchIdentities
    } catch {
      throw "Launch failed and owned process rollback could not be verified."
    }
    if (-not $rollback.Succeeded) {
      throw "Launch failed and owned process rollback could not be verified."
    }
  }
  throw $launchFailure
} finally {
  if ($runLock) {
    Exit-CampusRunLock -Lock $runLock
  }
}

Write-Output ([ordered]@{
  ready = $true
  state = $statePath
  frontend = "http://127.0.0.1:5176"
  gateway = "http://127.0.0.1:18171"
  mailpit = "http://127.0.0.1:8125"
  reuseBackend = $false
} | ConvertTo-Json)
