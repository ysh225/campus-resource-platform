$ErrorActionPreference = "Stop"

$script:CampusStateSchemaVersion = 2
$script:CampusStateOwner = "verify-campus-resource-platform"

function Get-NormalizedCampusRoot {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Root
  )
  return [IO.Path]::GetFullPath($Root).TrimEnd([char[]]@('\', '/'))
}

function Get-CampusRootHash {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Root
  )
  $normalized = (Get-NormalizedCampusRoot -Root $Root).ToLowerInvariant()
  $sha = [Security.Cryptography.SHA256]::Create()
  try {
    $hash = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($normalized))
    return (($hash | ForEach-Object { $_.ToString("x2") }) -join "").Substring(0, 20)
  } finally {
    $sha.Dispose()
  }
}

function Get-CampusRunDirectory {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Root
  )
  return Join-Path (Join-Path ([IO.Path]::GetTempPath()) "campus-resource-platform-verify") `
    (Get-CampusRootHash -Root $Root)
}

function Get-CampusDefaultStatePath {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Root
  )
  return Join-Path (Get-CampusRunDirectory -Root $Root) "state.json"
}

function Get-CampusRecoveryPath {
  param(
    [Parameter(Mandatory = $true)]
    [string]$StatePath
  )
  return $StatePath + ".recovery.json"
}

function Get-CampusMeshTokenPath {
  param(
    [Parameter(Mandatory = $true)]
    [string]$StatePath
  )
  return $StatePath + ".mesh.dpapi"
}

function Save-CampusMeshToken {
  param(
    [Parameter(Mandatory = $true)]
    [string]$StatePath,
    [Parameter(Mandatory = $true)]
    [string]$RunId,
    [Parameter(Mandatory = $true)]
    [string]$Token
  )
  $parsedRunId = [guid]::Empty
  if (-not [guid]::TryParse($RunId, [ref]$parsedRunId) -or [string]::IsNullOrWhiteSpace($Token)) {
    throw "Invalid verification mesh token parameters."
  }
  Add-Type -AssemblyName System.Security -ErrorAction Stop
  $normalizedRunId = $parsedRunId.ToString("N")
  $plainBytes = [Text.Encoding]::UTF8.GetBytes($Token)
  $entropy = [Text.Encoding]::UTF8.GetBytes("campus-mesh:$normalizedRunId")
  $protected = [System.Security.Cryptography.ProtectedData]::Protect(
    $plainBytes,
    $entropy,
    [System.Security.Cryptography.DataProtectionScope]::CurrentUser
  )
  $path = Get-CampusMeshTokenPath -StatePath $StatePath
  $dir = Split-Path -Parent $path
  if (-not [string]::IsNullOrWhiteSpace($dir)) {
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
  }
  $temp = $path + "." + [guid]::NewGuid().ToString("N") + ".tmp"
  try {
    [IO.File]::WriteAllBytes($temp, $protected)
    if (Test-Path -LiteralPath $path -PathType Leaf) {
      [IO.File]::Replace($temp, $path, $null)
    } else {
      [IO.File]::Move($temp, $path)
    }
  } finally {
    if (Test-Path -LiteralPath $temp -PathType Leaf) {
      Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue
    }
  }
}

function Read-CampusMeshToken {
  param(
    [Parameter(Mandatory = $true)]
    [string]$StatePath,
    [Parameter(Mandatory = $true)]
    [string]$RunId
  )
  $parsedRunId = [guid]::Empty
  if (-not [guid]::TryParse($RunId, [ref]$parsedRunId)) {
    throw "Invalid verification run identifier."
  }
  $path = Get-CampusMeshTokenPath -StatePath $StatePath
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
    throw "Missing verification mesh token for this run."
  }
  Add-Type -AssemblyName System.Security -ErrorAction Stop
  $normalizedRunId = $parsedRunId.ToString("N")
  $entropy = [Text.Encoding]::UTF8.GetBytes("campus-mesh:$normalizedRunId")
  try {
    $protected = [IO.File]::ReadAllBytes($path)
    $plainBytes = [System.Security.Cryptography.ProtectedData]::Unprotect(
      $protected,
      $entropy,
      [System.Security.Cryptography.DataProtectionScope]::CurrentUser
    )
    $token = [Text.Encoding]::UTF8.GetString($plainBytes)
    if ([string]::IsNullOrWhiteSpace($token)) {
      throw "Empty mesh token."
    }
    return $token
  } catch {
    throw "Unable to read trusted verification mesh token for this run."
  }
}

function Enter-CampusRunLock {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Root,
    [int]$TimeoutMilliseconds = 0
  )
  $lockName = "Local\CampusVerify_" + (Get-CampusRootHash -Root $Root)
  $mutex = New-Object Threading.Mutex($false, $lockName)
  $acquired = $false
  $abandoned = $false
  try {
    $acquired = $mutex.WaitOne($TimeoutMilliseconds, $false)
  } catch [Threading.AbandonedMutexException] {
    $acquired = $true
    $abandoned = $true
  } catch {
    $mutex.Dispose()
    throw "Unable to acquire the verification run lock."
  }
  if (-not $acquired) {
    $mutex.Dispose()
    throw "Another verification launch or cleanup is already running."
  }
  return [pscustomobject]@{
    Mutex = $mutex
    Name = $lockName
    Abandoned = $abandoned
  }
}

function Exit-CampusRunLock {
  param(
    [Parameter(Mandatory = $true)]
    $Lock
  )
  if ($null -eq $Lock -or $null -eq $Lock.Mutex) {
    return
  }
  try {
    $Lock.Mutex.ReleaseMutex()
  } finally {
    $Lock.Mutex.Dispose()
  }
}

function Assert-CampusStatePathAvailable {
  param(
    [Parameter(Mandatory = $true)]
    [string]$StatePath
  )
  if (Test-Path -LiteralPath $StatePath -PathType Leaf) {
    throw "An existing verification state must be cleaned or reviewed before starting another run."
  }
  $recoveryPath = Get-CampusRecoveryPath -StatePath $StatePath
  if (Test-Path -LiteralPath $recoveryPath -PathType Leaf) {
    throw "A verification recovery record exists and must be reviewed before starting another run."
  }
  if (Test-Path -LiteralPath (Get-CampusMeshTokenPath -StatePath $StatePath) -PathType Leaf) {
    throw "A verification mesh token exists and must be cleaned before starting another run."
  }
  if (Test-Path -LiteralPath ($StatePath + ".fixture.json") -PathType Leaf) {
    throw "A fixture manifest exists and must be finalized or recovered before starting another run."
  }
  if (Test-Path -LiteralPath ($StatePath + ".business.json") -PathType Leaf) {
    throw "A business cleanup record exists and must be finalized or recovered before starting another run."
  }
  $handoffs = @(Get-CampusHandoffRecords -StatePath $StatePath)
  if ($handoffs.Count -gt 0) {
    throw "A verification process handoff record exists and must be recovered before starting another run."
  }
}

function Assert-CampusTimestamp {
  param(
    [AllowNull()]
    [string]$Value
  )
  try {
    return [DateTimeOffset]::Parse(
      $Value,
      [Globalization.CultureInfo]::InvariantCulture,
      [Globalization.DateTimeStyles]::RoundtripKind
    ).UtcDateTime.ToString("o")
  } catch {
    throw "Invalid verification state timestamp."
  }
}

function Get-CampusObjectPropertyNames {
  param(
    [Parameter(Mandatory = $true)]
    $Value
  )
  if ($Value -is [Collections.IDictionary]) {
    return @($Value.Keys)
  }
  return @($Value.PSObject.Properties.Name)
}

function New-CampusRunState {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Root,
    [Parameter(Mandatory = $true)]
    $TargetDatabase,
    [string]$RunId = [guid]::NewGuid().ToString("N")
  )
  $parsedRunId = [guid]::Empty
  if (-not [guid]::TryParse($RunId, [ref]$parsedRunId)) {
    throw "Invalid verification run identifier."
  }
  $target = Resolve-SafeTestJdbcUrl -JdbcUrl (
    "jdbc:postgresql://$($TargetDatabase.Host):$($TargetDatabase.Port)/$($TargetDatabase.DatabaseName)"
  )
  return [ordered]@{
    schemaVersion = $script:CampusStateSchemaVersion
    runId = $parsedRunId.ToString("N")
    owner = $script:CampusStateOwner
    repoRoot = Get-NormalizedCampusRoot -Root $Root
    createdAtUtc = [DateTime]::UtcNow.ToString("o")
    targetDatabase = [ordered]@{
      host = $target.Host
      port = $target.Port
      databaseName = $target.DatabaseName
    }
    processes = @()
  }
}

function New-CampusRunProcessRecord {
  param(
    [Parameter(Mandatory = $true)]
    $Identity,
    [Parameter(Mandatory = $true)]
    [string]$Name,
    [Parameter(Mandatory = $true)]
    [string]$Role,
    [int]$Port = 0,
    [Parameter(Mandatory = $true)]
    [string]$CommandLineMarker
  )
  $verified = Assert-ProcessIdentity -Identity $Identity
  if ([string]::IsNullOrWhiteSpace($Name) -or
      [string]::IsNullOrWhiteSpace($Role) -or
      [string]::IsNullOrWhiteSpace([string]$verified.ownershipMarker) -or
      [string]::IsNullOrWhiteSpace($CommandLineMarker) -or
      $CommandLineMarker.Length -gt 512 -or
      $CommandLineMarker.Contains("`r") -or
      $CommandLineMarker.Contains("`n")) {
    throw "Invalid verification process record."
  }
  return [ordered]@{
    name = $Name
    role = $Role
    port = $Port
    pid = $verified.pid
    startTimeUtc = $verified.startTimeUtc
    executablePath = $verified.executablePath
    ownershipMarker = $verified.ownershipMarker
    commandLineMarker = $CommandLineMarker
    ownedByRun = $true
  }
}

function Assert-CampusRunState {
  param(
    [Parameter(Mandatory = $true)]
    $State,
    [string]$ExpectedRepoRoot
  )
  $topLevelNames = @(
    "schemaVersion",
    "runId",
    "owner",
    "repoRoot",
    "createdAtUtc",
    "targetDatabase",
    "processes"
  )
  $actualTopLevel = @(Get-CampusObjectPropertyNames -Value $State)
  if ($actualTopLevel.Count -ne $topLevelNames.Count -or
      @($topLevelNames | Where-Object { $actualTopLevel -cnotcontains $_ }).Count -gt 0) {
    throw "Invalid verification state schema."
  }
  if (($State.schemaVersion -isnot [int] -and $State.schemaVersion -isnot [long]) -or
      [int]$State.schemaVersion -ne $script:CampusStateSchemaVersion -or
      [string]$State.owner -cne $script:CampusStateOwner) {
    throw "Unsupported verification state schema."
  }
  $runId = [guid]::Empty
  if (-not [guid]::TryParse([string]$State.runId, [ref]$runId) -or
      [string]$State.runId -cne $runId.ToString("N")) {
    throw "Invalid verification run identifier."
  }
  $repoRoot = Get-NormalizedCampusRoot -Root ([string]$State.repoRoot)
  if (-not [string]::IsNullOrWhiteSpace($ExpectedRepoRoot) -and
      $repoRoot -ine (Get-NormalizedCampusRoot -Root $ExpectedRepoRoot)) {
    throw "Verification state belongs to another repository worktree."
  }
  [void](Assert-CampusTimestamp -Value ([string]$State.createdAtUtc))

  $targetNames = @("host", "port", "databaseName")
  $actualTargetNames = @(Get-CampusObjectPropertyNames -Value $State.targetDatabase)
  if ($actualTargetNames.Count -ne $targetNames.Count -or
      @($targetNames | Where-Object { $actualTargetNames -cnotcontains $_ }).Count -gt 0 -or
      ($State.targetDatabase.port -isnot [int] -and $State.targetDatabase.port -isnot [long])) {
    throw "Invalid verification target database."
  }
  $target = Resolve-SafeTestJdbcUrl -JdbcUrl (
    "jdbc:postgresql://$($State.targetDatabase.host):$($State.targetDatabase.port)/$($State.targetDatabase.databaseName)"
  )
  if ([int]$State.targetDatabase.port -ne $target.Port) {
    throw "Invalid verification target database."
  }

  $markerPattern = "\Aevent:Local\\CampusVerifyOwned_$([regex]::Escape([string]$State.runId))_[0-9a-f]{32}\z"
  $seen = New-Object System.Collections.Hashtable -ArgumentList @([StringComparer]::Ordinal)
  foreach ($process in @($State.processes)) {
    $recordNames = @(
      "name",
      "role",
      "port",
      "pid",
      "startTimeUtc",
      "executablePath",
      "ownershipMarker",
      "commandLineMarker",
      "ownedByRun"
    )
    $actualNames = @(Get-CampusObjectPropertyNames -Value $process)
    if ($actualNames.Count -ne $recordNames.Count -or
        @($recordNames | Where-Object { $actualNames -cnotcontains $_ }).Count -gt 0 -or
        [string]::IsNullOrWhiteSpace([string]$process.name) -or
        [string]::IsNullOrWhiteSpace([string]$process.role) -or
        ($process.port -isnot [int] -and $process.port -isnot [long]) -or
        [int]$process.port -lt 0 -or [int]$process.port -gt 65535 -or
        [string]::IsNullOrWhiteSpace([string]$process.executablePath) -or
        [string]::IsNullOrWhiteSpace([string]$process.ownershipMarker) -or
        -not [regex]::IsMatch(
          [string]$process.ownershipMarker,
          $markerPattern,
          [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
        ) -or
        [string]::IsNullOrWhiteSpace([string]$process.commandLineMarker) -or
        $process.ownedByRun -isnot [bool] -or
        -not $process.ownedByRun) {
      throw "Invalid verification process record."
    }
    $identity = Assert-ProcessIdentity -Identity ([pscustomobject]@{
      pid = $process.pid
      startTimeUtc = $process.startTimeUtc
      processName = Split-Path -Leaf ([string]$process.executablePath)
      executablePath = $process.executablePath
      ownershipMarker = $process.ownershipMarker
    })
    $identity.processName = $identity.processName -replace '\.exe$', ''
    $key = "$($identity.pid)|$($identity.startTimeUtc)"
    if ($seen.ContainsKey($key)) {
      throw "Duplicate verification process record."
    }
    $seen[$key] = $true
  }
  return $State
}

function Read-CampusRunState {
  param(
    [Parameter(Mandatory = $true)]
    [string]$StatePath,
    [string]$ExpectedRepoRoot
  )
  if (-not (Test-Path -LiteralPath $StatePath -PathType Leaf)) {
    return $null
  }
  try {
    $item = Get-Item -LiteralPath $StatePath -ErrorAction Stop
    if ($item.Length -le 0 -or $item.Length -gt 1048576) {
      throw "Invalid verification state."
    }
    $state = Get-Content -Raw -Encoding utf8 $StatePath | ConvertFrom-Json -ErrorAction Stop
    return Assert-CampusRunState -State $state -ExpectedRepoRoot $ExpectedRepoRoot
  } catch {
    throw "Invalid or untrusted verification state."
  }
}

function Read-CampusHandoffFile {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path,
    [string]$ExpectedRepoRoot
  )
  try {
    $item = Get-Item -LiteralPath $Path -ErrorAction Stop
    if ($item.Length -le 0 -or $item.Length -gt 65536) {
      throw "Invalid handoff record."
    }
    $record = Get-Content -Raw -Encoding utf8 $Path | ConvertFrom-Json -ErrorAction Stop
    $names = @(Get-CampusObjectPropertyNames -Value $record)
    $expectedNames = @("schemaVersion", "kind", "repoRoot", "runId", "identity")
    if ($names.Count -ne $expectedNames.Count -or
        @($expectedNames | Where-Object { $names -notcontains $_ }).Count -gt 0 -or
        [int]$record.schemaVersion -ne 1 -or
        [string]$record.kind -cne "verification-process-handoff") {
      throw "Invalid handoff record."
    }
    $runId = [guid]::Empty
    if (-not [guid]::TryParse([string]$record.runId, [ref]$runId) -or
        [string]$record.runId -cne $runId.ToString("N")) {
      throw "Invalid handoff record."
    }
    $repoRoot = Get-NormalizedCampusRoot -Root ([string]$record.repoRoot)
    if (-not [string]::IsNullOrWhiteSpace($ExpectedRepoRoot) -and
        $repoRoot -ine (Get-NormalizedCampusRoot -Root $ExpectedRepoRoot)) {
      throw "Handoff record belongs to another repository worktree."
    }
    $identity = Assert-ProcessIdentity -Identity $record.identity
    if (-not $identity.PSObject.Properties["ownershipMarker"]) {
      throw "Invalid handoff record."
    }
    $expectedPrefix = "event:Local\CampusVerifyOwned_$($runId.ToString("N"))_"
    if (-not ([string]$identity.ownershipMarker).StartsWith(
        $expectedPrefix,
        [StringComparison]::Ordinal)) {
      throw "Invalid handoff record."
    }
    return [pscustomobject]@{
      Path = $item.FullName
      RepoRoot = $repoRoot
      RunId = $runId.ToString("N")
      Identity = $identity
    }
  } catch {
    throw "Invalid or untrusted process handoff record."
  }
}

function Get-CampusHandoffRecords {
  param(
    [Parameter(Mandatory = $true)]
    [string]$StatePath,
    [string]$ExpectedRepoRoot
  )
  $directory = Split-Path -Parent $StatePath
  if ([string]::IsNullOrWhiteSpace($directory) -or
      -not (Test-Path -LiteralPath $directory -PathType Container)) {
    return @()
  }
  $records = @()
  foreach ($file in @(Get-ChildItem -LiteralPath $directory -Filter "handoff-*.json" -File -ErrorAction SilentlyContinue)) {
    $records += Read-CampusHandoffFile -Path $file.FullName -ExpectedRepoRoot $ExpectedRepoRoot
  }
  $deduped = New-Object System.Collections.ArrayList
  $seen = New-Object System.Collections.Hashtable -ArgumentList @([StringComparer]::Ordinal)
  foreach ($record in $records) {
    $key = "$($record.RunId)|$($record.Identity.pid)|$($record.Identity.startTimeUtc)|$($record.Identity.executablePath)|$($record.Identity.ownershipMarker)"
    if (-not $seen.ContainsKey($key)) {
      $seen[$key] = $true
      [void]$deduped.Add($record)
    }
  }
  return @($deduped)
}

function Write-CampusHandoffRecord {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path,
    [Parameter(Mandatory = $true)]
    [string]$RepoRoot,
    [Parameter(Mandatory = $true)]
    [string]$RunId,
    [Parameter(Mandatory = $true)]
    $Identity
  )
  $parsedRunId = [guid]::Empty
  if (-not [guid]::TryParse($RunId, [ref]$parsedRunId)) {
    throw "Invalid verification run identifier."
  }
  $normalizedRunId = $parsedRunId.ToString("N")
  $verified = Assert-ProcessIdentity -Identity $Identity -AllowAdditionalProperties
  if (-not $verified.PSObject.Properties["ownershipMarker"]) {
    throw "Invalid handoff identity."
  }
  $recordIdentity = [pscustomobject]@{
    pid = $verified.pid
    startTimeUtc = $verified.startTimeUtc
    processName = $verified.processName
    executablePath = $verified.executablePath
    ownershipMarker = $verified.ownershipMarker
  }
  $record = [ordered]@{
    schemaVersion = 1
    kind = "verification-process-handoff"
    repoRoot = Get-NormalizedCampusRoot -Root $RepoRoot
    runId = $normalizedRunId
    identity = $recordIdentity
  }
  Write-CampusAtomicJson -Path $Path -Value $record
}

function Remove-CampusHandoffIdentityFile {
  param(
    [Parameter(Mandatory = $true)]
    $Identity
  )
  $verified = Assert-ProcessIdentity -Identity $Identity -AllowAdditionalProperties
  if (-not $verified.PSObject.Properties["handoffPath"]) {
    return
  }
  $path = [string]$verified.handoffPath
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
    return
  }
  $record = Read-CampusHandoffFile -Path $path
  $recordIdentity = $record.Identity
  if ($recordIdentity.pid -ne $verified.pid -or
      $recordIdentity.startTimeUtc -cne $verified.startTimeUtc -or
      $recordIdentity.executablePath -ine $verified.executablePath -or
      [string]$recordIdentity.ownershipMarker -cne [string]$verified.ownershipMarker) {
    throw "Handoff identity no longer matches."
  }
  Remove-Item -LiteralPath $path -Force
}

function Remove-CampusHandoffFilesForState {
  param(
    [Parameter(Mandatory = $true)]
    [string]$StatePath,
    [Parameter(Mandatory = $true)]
    $State
  )
  $records = @(Get-CampusHandoffRecords -StatePath $StatePath -ExpectedRepoRoot ([string]$State.repoRoot))
  foreach ($record in $records) {
    if ([string]$record.RunId -cne [string]$State.runId) {
      throw "A handoff record from another run exists in this state directory."
    }
    Remove-Item -LiteralPath $record.Path -Force
  }
}

function Read-CampusEffectiveRunState {
  param(
    [Parameter(Mandatory = $true)]
    [string]$StatePath,
    [string]$ExpectedRepoRoot
  )
  $recoveryPath = Get-CampusRecoveryPath -StatePath $StatePath
  $hasPrimary = Test-Path -LiteralPath $StatePath -PathType Leaf
  $hasRecovery = Test-Path -LiteralPath $recoveryPath -PathType Leaf
  $handoffs = @(Get-CampusHandoffRecords -StatePath $StatePath -ExpectedRepoRoot $ExpectedRepoRoot)
  if (-not $hasPrimary -and -not $hasRecovery -and $handoffs.Count -eq 0) {
    return $null
  }
  $primary = if ($hasPrimary) {
    Read-CampusRunState -StatePath $StatePath -ExpectedRepoRoot $ExpectedRepoRoot
  } else {
    $null
  }
  $recovery = if ($hasRecovery) {
    Read-CampusRunState -StatePath $recoveryPath -ExpectedRepoRoot $ExpectedRepoRoot
  } else {
    $null
  }
  if ($primary -and $recovery -and
      ([string]$primary.runId -cne [string]$recovery.runId -or
       [string]$primary.targetDatabase.host -cne [string]$recovery.targetDatabase.host -or
       [int]$primary.targetDatabase.port -ne [int]$recovery.targetDatabase.port -or
       [string]$primary.targetDatabase.databaseName -cne [string]$recovery.targetDatabase.databaseName)) {
    throw "Primary state and recovery state belong to different runs."
  }

  $base = if ($primary) { $primary } elseif ($recovery) { $recovery } else { $null }
  $runIds = @()
  if ($base) {
    $runIds += [string]$base.runId
  }
  foreach ($handoff in $handoffs) {
    $runIds += [string]$handoff.RunId
  }
  $uniqueRunIds = @($runIds | Select-Object -Unique)
  if ($uniqueRunIds.Count -ne 1) {
    throw "Handoff records belong to different runs."
  }
  $effectiveRunId = [string]$uniqueRunIds[0]

  $effectiveRepoRoot = if ($base) {
    Get-NormalizedCampusRoot -Root ([string]$base.repoRoot)
  } elseif ($handoffs.Count -gt 0) {
    Get-NormalizedCampusRoot -Root ([string]$handoffs[0].RepoRoot)
  } else {
    throw "Verification state has no repository root."
  }
  foreach ($handoff in $handoffs) {
    if ((Get-NormalizedCampusRoot -Root ([string]$handoff.RepoRoot)) -ine $effectiveRepoRoot) {
      throw "Handoff records belong to different repository worktrees."
    }
  }

  $target = if ($base) {
    [pscustomobject]@{
      Host = [string]$base.targetDatabase.host
      Port = [int]$base.targetDatabase.port
      DatabaseName = [string]$base.targetDatabase.databaseName
    }
  } else {
    [pscustomobject]@{
      Host = "127.0.0.1"
      Port = 5432
      DatabaseName = "campus_smoke"
    }
  }
  $merged = New-CampusRunState -Root $effectiveRepoRoot `
    -TargetDatabase ([pscustomobject]@{
      Host = $target.Host
      Port = $target.Port
      DatabaseName = $target.DatabaseName
    }) -RunId $effectiveRunId
  if ($base) {
    $merged.createdAtUtc = [string]$base.createdAtUtc
  }

  $byKey = New-Object System.Collections.Hashtable -ArgumentList @([StringComparer]::Ordinal)
  $mergedProcesses = New-Object System.Collections.ArrayList
  $stateRecords = @()
  if ($primary) {
    $stateRecords += @($primary.processes)
  }
  if ($recovery) {
    $stateRecords += @($recovery.processes)
  }
  foreach ($handoff in $handoffs) {
    $stateRecords += New-CampusRunProcessRecord -Identity $handoff.Identity `
      -Name "handoff-pending" -Role "handoff-pending" `
      -CommandLineMarker "handoff runId=$effectiveRunId"
  }
  foreach ($record in $stateRecords) {
    $key = "$([int]$record.pid)|$([string]$record.startTimeUtc)"
    if ($byKey.ContainsKey($key)) {
      $existing = $byKey[$key]
      if ([string]$existing.executablePath -ine [string]$record.executablePath -or
          [string]$existing.ownershipMarker -cne [string]$record.ownershipMarker) {
        throw "Verification state contains conflicting process records."
      }
      continue
    }
    $byKey[$key] = $record
    [void]$mergedProcesses.Add($record)
  }
  $merged.processes = @($mergedProcesses)
  return Assert-CampusRunState -State $merged -ExpectedRepoRoot $ExpectedRepoRoot
}

function Write-CampusAtomicJson {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path,
    [Parameter(Mandatory = $true)]
    $Value
  )
  $directory = Split-Path -Parent $Path
  if ([string]::IsNullOrWhiteSpace($directory)) {
    throw "Invalid verification state path."
  }
  New-Item -ItemType Directory -Force -Path $directory | Out-Null
  $temporaryPath = Join-Path $directory ("." + [guid]::NewGuid().ToString("N") + ".tmp")
  $backupPath = Join-Path $directory ("." + [guid]::NewGuid().ToString("N") + ".bak")
  $json = $Value | ConvertTo-Json -Depth 12
  $bytes = [Text.UTF8Encoding]::new($false).GetBytes($json)
  try {
    $stream = New-Object IO.FileStream(
      $temporaryPath,
      [IO.FileMode]::CreateNew,
      [IO.FileAccess]::Write,
      [IO.FileShare]::None
    )
    try {
      $stream.Write($bytes, 0, $bytes.Length)
      $stream.Flush($true)
    } finally {
      $stream.Dispose()
    }
    [void](Get-Content -Raw -Encoding utf8 $temporaryPath | ConvertFrom-Json -ErrorAction Stop)

    if (Test-Path -LiteralPath $Path -PathType Leaf) {
      [IO.File]::Replace($temporaryPath, $Path, $backupPath, $true)
      Remove-Item -LiteralPath $backupPath -Force -ErrorAction SilentlyContinue
    } else {
      [IO.File]::Move($temporaryPath, $Path)
    }
  } finally {
    if (Test-Path -LiteralPath $temporaryPath) {
      Remove-Item -LiteralPath $temporaryPath -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $backupPath) {
      Remove-Item -LiteralPath $backupPath -Force -ErrorAction SilentlyContinue
    }
  }
}

function Save-CampusRunState {
  param(
    [Parameter(Mandatory = $true)]
    [string]$StatePath,
    [Parameter(Mandatory = $true)]
    $State,
    [string]$ExpectedRepoRoot
  )
  [void](Assert-CampusRunState -State $State -ExpectedRepoRoot $ExpectedRepoRoot)
  Write-CampusAtomicJson -Path $StatePath -Value $State
}

function Save-CampusRecoveryState {
  param(
    [Parameter(Mandatory = $true)]
    [string]$StatePath,
    [Parameter(Mandatory = $true)]
    $State,
    [string]$ExpectedRepoRoot
  )
  [void](Assert-CampusRunState -State $State -ExpectedRepoRoot $ExpectedRepoRoot)
  Write-CampusAtomicJson -Path (Get-CampusRecoveryPath -StatePath $StatePath) -Value $State
}

function Get-CampusProcessIdentityFromRecord {
  param(
    [Parameter(Mandatory = $true)]
    $Record,
    [System.Diagnostics.Process]$Process
  )
  $ownsProcess = $false
  if (-not $Process) {
    $Process = Get-Process -Id ([int]$Record.pid) -ErrorAction SilentlyContinue
    $ownsProcess = $true
  }
  if (-not $Process) {
    return $null
  }
  try {
    $actual = New-ProcessIdentity -Process $Process
    if ($actual.pid -ne [int]$Record.pid -or
        $actual.startTimeUtc -cne [string]$Record.startTimeUtc -or
        $actual.executablePath -ine [string]$Record.executablePath) {
      throw "Recorded process identity no longer matches."
    }
    if (-not [CampusProcessOwnership]::ProcessHoldsOwnershipMarker(
      $Process.Handle,
      [string]$Record.ownershipMarker
    )) {
      throw "Recorded process does not hold the expected ownership marker."
    }
    return $actual
  } finally {
    if ($ownsProcess -and $Process) {
      $Process.Dispose()
    }
  }
}

function Test-CampusRunStateLiveProcesses {
  param(
    [Parameter(Mandatory = $true)]
    $State
  )
  foreach ($record in @($State.processes)) {
    $process = Get-Process -Id ([int]$record.pid) -ErrorAction SilentlyContinue
    if (-not $process) {
      return $false
    }
    try {
      [void](Get-CampusProcessIdentityFromRecord -Record $record -Process $process)
    } catch {
      return $false
    } finally {
      $process.Dispose()
    }
  }
  return $true
}

function Get-CampusOwnedProcessTree {
  param(
    [Parameter(Mandatory = $true)]
    $State
  )
  $snapshot = @([CampusProcessOwnership]::GetProcessEntries())
  $known = @{}
  try {
    $rootIndex = -1
    foreach ($record in @($State.processes)) {
      $rootIndex++
      $process = Get-Process -Id ([int]$record.pid) -ErrorAction SilentlyContinue
      if (-not $process) {
        $rootStart = [DateTimeOffset]::Parse(
          (Assert-CampusTimestamp -Value ([string]$record.startTimeUtc))
        ).UtcDateTime
        $childEntries = @($snapshot | Where-Object {
          [int]$_.ParentPid -eq [int]$record.pid -and
            ([DateTimeOffset]::Parse((Assert-CampusTimestamp -Value ([string]$_.StartTimeUtc))).UtcDateTime -ge $rootStart)
        })
        $markerAlive = [CampusProcessOwnership]::OwnershipMarkerExists([string]$record.ownershipMarker)
        if ($childEntries.Count -gt 0 -and -not $markerAlive) {
          throw "Cannot prove ownership of descendants after the recorded root process exited."
        }
        if ($markerAlive) {
          $matchedDirectChildren = @{}
          foreach ($entry in $snapshot) {
            $candidatePid = [int]$entry.Pid
            if ($candidatePid -eq $PID -or $known.ContainsKey($candidatePid)) {
              continue
            }
            $candidateStart = Assert-CampusTimestamp -Value ([string]$entry.StartTimeUtc)
            if ([DateTimeOffset]::Parse($candidateStart).UtcDateTime -lt $rootStart) {
              continue
            }
            $candidateProcess = Get-Process -Id $candidatePid -ErrorAction SilentlyContinue
            if (-not $candidateProcess) {
              continue
            }
            try {
              if (-not [CampusProcessOwnership]::ProcessHoldsOwnershipMarker(
                $candidateProcess.Handle,
                [string]$record.ownershipMarker
              )) {
                $candidateProcess.Dispose()
                continue
              }
              $candidateIdentity = New-ProcessIdentity -Process $candidateProcess
              if ($candidateIdentity.startTimeUtc -cne $candidateStart -or
                  [string]::IsNullOrWhiteSpace([string]$entry.ExecutablePath) -or
                  $candidateIdentity.executablePath -ine [string]$entry.ExecutablePath) {
                throw "Descendant process identity could not be verified."
              }
              $known[$candidatePid] = [pscustomobject]@{
                Process = $candidateProcess
                Identity = $candidateIdentity
                Record = $null
                OwnershipMarker = [string]$record.ownershipMarker
                Depth = 1
                RootOrder = $rootIndex
              }
              if ([int]$entry.ParentPid -eq [int]$record.pid) {
                $matchedDirectChildren[$candidatePid] = $true
              }
            } catch {
              $candidateProcess.Dispose()
              throw
            }
          }
          foreach ($childEntry in $childEntries) {
            if (-not $matchedDirectChildren.ContainsKey([int]$childEntry.Pid)) {
              throw "Cannot prove ownership of descendants after the recorded root process exited."
            }
          }
        }
        continue
      }
      try {
        $identity = Get-CampusProcessIdentityFromRecord -Record $record -Process $process
        $known[[int]$record.pid] = [pscustomobject]@{
          Process = $process
          Identity = $identity
          Record = $record
          OwnershipMarker = [string]$record.ownershipMarker
          Depth = 0
          RootOrder = $rootIndex
        }
      } catch {
        $process.Dispose()
        throw
      }
    }

    $changed = $true
    while ($changed) {
      $changed = $false
      foreach ($entry in $snapshot) {
        $childPid = [int]$entry.Pid
        $parentPid = [int]$entry.ParentPid
        if ($known.ContainsKey($childPid) -or -not $known.ContainsKey($parentPid)) {
          continue
        }
        $parent = $known[$parentPid]
        $childStart = Assert-CampusTimestamp -Value ([string]$entry.StartTimeUtc)
        if ([DateTimeOffset]::Parse($childStart).UtcDateTime -lt
            [DateTimeOffset]::Parse($parent.Identity.startTimeUtc).UtcDateTime) {
          continue
        }
        $process = Get-Process -Id $childPid -ErrorAction SilentlyContinue
        if (-not $process) {
          continue
        }
        try {
          $identity = New-ProcessIdentity -Process $process
          if ($identity.startTimeUtc -cne $childStart -or
              [string]::IsNullOrWhiteSpace([string]$entry.ExecutablePath) -or
              $identity.executablePath -ine [string]$entry.ExecutablePath) {
            throw "Descendant process identity could not be verified."
          }
          $known[$childPid] = [pscustomobject]@{
            Process = $process
            Identity = $identity
            Record = $null
            OwnershipMarker = $parent.OwnershipMarker
            Depth = [int]$parent.Depth + 1
            RootOrder = [int]$parent.RootOrder
          }
          $changed = $true
        } catch {
          $process.Dispose()
          throw
        }
      }
    }

    $results = @()
    foreach ($item in $known.Values) {
      $results += $item
    }
    return @($results | Sort-Object `
      @{ Expression = { $_.Depth }; Descending = $true }, `
      @{ Expression = { $_.RootOrder }; Descending = $true })
  } catch {
    foreach ($item in $known.Values) {
      if ($item.Process) {
        $item.Process.Dispose()
      }
    }
    throw
  }
}

function Stop-CampusOwnedProcessTree {
  param(
    [Parameter(Mandatory = $true)]
    $State
  )
  $stopped = @()
  $failures = @()
  $maxPasses = 3
  for ($pass = 1; $pass -le $maxPasses; $pass++) {
    $tree = @(Get-CampusOwnedProcessTree -State $State)
    try {
      foreach ($item in $tree) {
        try {
          if (-not $item.Process) {
            continue
          }
          $item.Process.Refresh()
          if ($item.Process.HasExited) {
            $stopped += $item
            continue
          }
          $actual = New-ProcessIdentity -Process $item.Process
          if ($actual.pid -ne $item.Identity.pid -or
              $actual.startTimeUtc -cne $item.Identity.startTimeUtc -or
              $actual.executablePath -ine $item.Identity.executablePath) {
            throw "Process identity changed before termination."
          }
          if ($item.Record -and -not [CampusProcessOwnership]::ProcessHoldsOwnershipMarker(
            $item.Process.Handle,
            [string]$item.Record.ownershipMarker
          )) {
            throw "Process ownership marker verification failed before termination."
          }
          try {
            $item.Process.Kill()
          } catch {
            $item.Process.Refresh()
            if (-not $item.Process.HasExited) {
              throw
            }
          }
          if (-not $item.Process.WaitForExit(5000)) {
            throw "Process did not exit after termination."
          }
          $stopped += $item
        } catch {
          $failures += $item
        }
      }
    } finally {
      foreach ($item in $tree) {
        if ($item.Process) {
          $item.Process.Dispose()
        }
      }
    }
    if ($failures.Count -gt 0) {
      break
    }
    $markersStillAlive = $false
    $deadline = [DateTime]::UtcNow.AddMilliseconds(500)
    do {
      $markersStillAlive = $false
      foreach ($record in @($State.processes)) {
        if ([CampusProcessOwnership]::OwnershipMarkerExists([string]$record.ownershipMarker)) {
          $markersStillAlive = $true
          break
        }
      }
      if (-not $markersStillAlive) {
        break
      }
      Start-Sleep -Milliseconds 50
    } while ([DateTime]::UtcNow -lt $deadline)
    if (-not $markersStillAlive) {
      break
    }
    if ($pass -eq $maxPasses) {
      foreach ($record in @($State.processes)) {
        if ([CampusProcessOwnership]::OwnershipMarkerExists([string]$record.ownershipMarker)) {
          $failures += [pscustomobject]@{
            Process = $null
            Identity = [pscustomobject]@{
              pid = [int]$record.pid
              startTimeUtc = [string]$record.startTimeUtc
              processName = (Split-Path -Leaf ([string]$record.executablePath)) -replace '\.exe$', ''
              executablePath = [string]$record.executablePath
              ownershipMarker = [string]$record.ownershipMarker
            }
            Record = $record
          }
        }
      }
    }
  }
  return [pscustomobject]@{
    Succeeded = ($failures.Count -eq 0)
    Stopped = $stopped
    Failures = $failures
  }
}

function Remove-CampusStateFiles {
  param(
    [Parameter(Mandatory = $true)]
    [string]$StatePath,
    $State
  )
  if ($State) {
    Remove-CampusHandoffFilesForState -StatePath $StatePath -State $State
  }
  $meshPath = Get-CampusMeshTokenPath -StatePath $StatePath
  foreach ($path in @($StatePath, (Get-CampusRecoveryPath -StatePath $StatePath), $meshPath)) {
    if (Test-Path -LiteralPath $path -PathType Leaf) {
      Remove-Item -LiteralPath $path -Force -ErrorAction Stop
    }
  }
  $handoffsRemaining = if ($State) {
    @(Get-CampusHandoffRecords -StatePath $StatePath -ExpectedRepoRoot ([string]$State.repoRoot)).Count
  } else {
    0
  }
  return -not (Test-Path -LiteralPath $StatePath -PathType Leaf) -and
    -not (Test-Path -LiteralPath (Get-CampusRecoveryPath -StatePath $StatePath) -PathType Leaf) -and
    -not (Test-Path -LiteralPath $meshPath -PathType Leaf) -and
    $handoffsRemaining -eq 0
}

function Invoke-CampusStartupRollback {
  param(
    [Parameter(Mandatory = $true)]
    [string]$StatePath,
    [Parameter(Mandatory = $true)]
    $State,
    [object[]]$Identities = @()
  )
  $rollbackState = New-CampusRunState -Root ([string]$State.repoRoot) `
    -TargetDatabase $State.targetDatabase -RunId ([string]$State.runId)
  $rollbackState.createdAtUtc = $State.createdAtUtc
  $rollbackState.processes = @($State.processes)
  $known = New-Object System.Collections.Hashtable -ArgumentList @([StringComparer]::Ordinal)
  foreach ($record in @($rollbackState.processes)) {
    $known["$([int]$record.pid)|$([string]$record.startTimeUtc)"] = $true
  }
  foreach ($identity in $Identities) {
    $verified = Assert-ProcessIdentity -Identity $identity
    $key = "$($verified.pid)|$($verified.startTimeUtc)"
    if (-not $known.ContainsKey($key)) {
      $rollbackState.processes = @($rollbackState.processes) +
        (New-CampusRunProcessRecord -Identity $verified -Name "startup-pending" -Role "startup-pending" `
          -CommandLineMarker "startup-rollback runId=$($rollbackState.runId)")
      $known[$key] = $true
    }
  }

  $processResult = $null
  $verificationFailure = $null
  try {
    $processResult = Stop-CampusOwnedProcessTree -State $rollbackState
  } catch {
    $verificationFailure = $_
  }
  if ($verificationFailure) {
    try {
      Save-CampusRecoveryState -StatePath $StatePath -State $rollbackState `
        -ExpectedRepoRoot ([string]$rollbackState.repoRoot)
    } catch {
      throw "Startup rollback failed and no safe recovery record could be written. $($_.Exception.Message)"
    }
    return [pscustomobject]@{
      Succeeded = $false
      StateRemoved = $false
      Stopped = @()
      RemainingIdentities = @($Identities)
      RecoveryPath = (Get-CampusRecoveryPath -StatePath $StatePath)
    }
  }
  if ($processResult.Succeeded) {
    try {
      $removed = Remove-CampusStateFiles -StatePath $StatePath -State $rollbackState
    } catch {
      $removed = $false
    }
    if ($removed) {
      return [pscustomobject]@{
        Succeeded = $true
        StateRemoved = $true
        Stopped = $processResult.Stopped
        RemainingIdentities = @()
        RecoveryPath = $null
      }
    }
  }

  try {
    Save-CampusRecoveryState -StatePath $StatePath -State $rollbackState `
      -ExpectedRepoRoot ([string]$rollbackState.repoRoot)
  } catch {
    throw "Startup rollback failed and no safe recovery record could be written."
  }
  $remaining = @($processResult.Failures | ForEach-Object { $_.Identity })
  return [pscustomobject]@{
    Succeeded = $false
    StateRemoved = $false
    Stopped = $processResult.Stopped
    RemainingIdentities = $remaining
    RecoveryPath = (Get-CampusRecoveryPath -StatePath $StatePath)
  }
}

function Invoke-CampusStateCleanup {
  param(
    [Parameter(Mandatory = $true)]
    [string]$StatePath,
    [Parameter(Mandatory = $true)]
    $State
  )
  $processResult = Stop-CampusOwnedProcessTree -State $State
  if (-not $processResult.Succeeded) {
    try {
      Save-CampusRecoveryState -StatePath $StatePath -State $State `
        -ExpectedRepoRoot ([string]$State.repoRoot)
    } catch {
      throw "Cleanup failed and no safe recovery record could be written."
    }
    return [pscustomobject]@{
      Succeeded = $false
      StateRemoved = $false
      Stopped = $processResult.Stopped
      Failures = $processResult.Failures
      RecoveryPath = (Get-CampusRecoveryPath -StatePath $StatePath)
    }
  }
  $removed = Remove-CampusStateFiles -StatePath $StatePath -State $State
  return [pscustomobject]@{
    Succeeded = $removed
    StateRemoved = $removed
    Stopped = $processResult.Stopped
    Failures = @()
    RecoveryPath = if ($removed) { $null } else { (Get-CampusRecoveryPath -StatePath $StatePath) }
  }
}
