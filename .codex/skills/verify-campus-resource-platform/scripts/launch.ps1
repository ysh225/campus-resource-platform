param(
  [switch]$ReuseCurrent,
  [switch]$NoVite,
  [switch]$StartMailpit,
  [switch]$AllowDatabaseWrites,
  [string]$Root,
  [string]$StatePath,
  [string]$BackendScriptPath,
  [int[]]$BackendPorts = @(8091, 8092, 8093, 8094, 18171),
  [int]$ViteReadyTimeoutSeconds = 30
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
  Join-Path (Join-Path ([System.IO.Path]::GetTempPath()) "campus-resource-platform-verify") "state.json"
}
$stateDir = Split-Path -Parent $statePath
if ([string]::IsNullOrWhiteSpace($stateDir)) {
  throw "StatePath must include a parent directory."
}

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
& $backendScript -Root $root -StatePath $statePath `
  -StartMailpit:$StartMailpit -AllowDatabaseWrites:$AllowDatabaseWrites
$state = Get-State $statePath
if (-not $state) {
  throw "Backend launch did not create a state manifest."
}

$mailpitProcessName = if (-not [string]::IsNullOrWhiteSpace($env:CAMPUS_MAILPIT_EXE)) {
  [IO.Path]::GetFileNameWithoutExtension($env:CAMPUS_MAILPIT_EXE)
} else {
  "mailpit"
}

$vite = $null
try {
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
      -OutputPath $viteOut -ErrorPath $viteErr
    $state | Add-Member -NotePropertyName vite -NotePropertyValue ([ordered]@{
      pid = $vite.pid
      startTime = $vite.startTimeUtc
      port = 5176
      url = $viteUrl
    }) -Force
    $state.createdFrontendEnv = $false
    Save-State $statePath $state
    if (-not (Wait-Http $viteUrl $ViteReadyTimeoutSeconds)) {
      throw "Vite did not become ready; inspect $viteOut and $viteErr"
    }
  }

  Save-State $statePath $state
} catch {
  $launchFailure = $_
  $launchIdentities = @()
  try {
    $launchIdentities = @(Get-LaunchStateIdentities -State $state -MailpitProcessName $mailpitProcessName)
  } catch {
    throw "Launch failed and owned process rollback could not be verified."
  }
  if ($vite -and -not ($launchIdentities | Where-Object { $_.pid -eq $vite.pid -and $_.startTimeUtc -ceq $vite.startTimeUtc })) {
    $launchIdentities += $vite
  }
  $rollback = Invoke-OwnedStartupRollback -StatePath $statePath -Identities $launchIdentities
  if (-not $rollback.Succeeded) {
    throw "Launch failed and owned process rollback could not be verified."
  }
  throw $launchFailure
}

Write-Output ([ordered]@{
  ready = $true
  state = $statePath
  frontend = "http://127.0.0.1:5176"
  gateway = "http://127.0.0.1:18171"
  mailpit = "http://127.0.0.1:8125"
  reuseBackend = $state.reuseBackend
} | ConvertTo-Json)
