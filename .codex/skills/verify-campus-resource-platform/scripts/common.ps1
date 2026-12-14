$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "process-ownership.ps1")
. (Join-Path $PSScriptRoot "run-state.ps1")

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

function Read-CampusEnvValues {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Root,
    [Parameter(Mandatory = $true)]
    [string[]]$AllowedKeys,
    [string[]]$RequiredKeys = @()
  )

  $path = Join-Path $Root ".env.local"
  if (-not (Test-Path -LiteralPath $path)) {
    throw "Missing ignored environment file: $path"
  }

  $allowed = New-Object System.Collections.Hashtable -ArgumentList @([StringComparer]::Ordinal)
  $allowedCanonical = New-Object System.Collections.Hashtable -ArgumentList @([StringComparer]::OrdinalIgnoreCase)
  foreach ($key in $AllowedKeys) {
    if (-not [string]::IsNullOrWhiteSpace($key)) {
      if ($allowed.ContainsKey($key)) {
        throw "Duplicate allowed environment key: $key"
      }
      $allowed[$key] = $true
      $allowedCanonical[$key] = $key
    }
  }
  if ($allowed.Count -eq 0) {
    throw "At least one allowed environment key is required."
  }

  $values = New-Object System.Collections.Hashtable -ArgumentList @([StringComparer]::Ordinal)
  Get-Content -Encoding utf8 $path | ForEach-Object {
    if ($_ -match "^\s*([^#][^=]*)=(.*)$") {
      $key = $matches[1].Trim()
      if (-not $allowed.ContainsKey($key)) {
        if ($allowedCanonical.ContainsKey($key)) {
          throw "Environment key case mismatch: $($allowedCanonical[$key])"
        }
        return
      }
      if ($values.ContainsKey($key)) {
        throw "Duplicate environment key: $key"
      }
      $values[$key] = $matches[2]
    }
  }

  foreach ($key in $RequiredKeys) {
    if (-not $values.ContainsKey($key) -or [string]::IsNullOrWhiteSpace($values[$key])) {
      throw "Missing required environment key: $key"
    }
  }
  return $values
}

function New-CampusSystemEnvironment {
  param(
    [Parameter(Mandatory = $true)]
    [string]$ExecutablePath
  )

  $systemRoot = [Environment]::GetEnvironmentVariable("SystemRoot", "Process")
  if ([string]::IsNullOrWhiteSpace($systemRoot)) {
    throw "Unable to resolve the Windows system root."
  }
  $windowsDirectory = [Environment]::GetEnvironmentVariable("WINDIR", "Process")
  if ([string]::IsNullOrWhiteSpace($windowsDirectory)) {
    $windowsDirectory = $systemRoot
  }
  $tempPath = [IO.Path]::GetTempPath().TrimEnd("\")
  $userProfile = [Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile)
  $homeDrive = ""
  $homePath = "\"
  if ($userProfile.Length -ge 2) {
    $homeDrive = $userProfile.Substring(0, 2)
  }
  if ($userProfile.Length -gt 2) {
    $homePath = $userProfile.Substring(2)
  }

  $executableDirectory = Split-Path -Parent $ExecutablePath
  $environment = @{
    SystemRoot = $systemRoot
    WINDIR = $windowsDirectory
    SystemDrive = if ([string]::IsNullOrWhiteSpace([Environment]::GetEnvironmentVariable("SystemDrive", "Process"))) { $homeDrive } else { [Environment]::GetEnvironmentVariable("SystemDrive", "Process") }
    TEMP = $tempPath
    TMP = $tempPath
    PATH = "$executableDirectory;$systemRoot\System32;$systemRoot"
    PATHEXT = ".COM;.EXE;.BAT;.CMD"
    COMSPEC = "$systemRoot\System32\cmd.exe"
    USERPROFILE = $userProfile
    HOMEDRIVE = $homeDrive
    HOMEPATH = $homePath
    APPDATA = [Environment]::GetFolderPath([Environment+SpecialFolder]::ApplicationData)
    LOCALAPPDATA = [Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)
    PROGRAMDATA = [Environment]::GetFolderPath([Environment+SpecialFolder]::CommonApplicationData)
    PROGRAMFILES = [Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFiles)
    "PROGRAMFILES(X86)" = [Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFilesX86)
    NUMBER_OF_PROCESSORS = [string][Environment]::ProcessorCount
    PROCESSOR_ARCHITECTURE = [Environment]::GetEnvironmentVariable("PROCESSOR_ARCHITECTURE", "Process")
    PROCESSOR_IDENTIFIER = [Environment]::GetEnvironmentVariable("PROCESSOR_IDENTIFIER", "Process")
    OS = [Environment]::GetEnvironmentVariable("OS", "Process")
    COMPUTERNAME = [Environment]::GetEnvironmentVariable("COMPUTERNAME", "Process")
    USERNAME = [Environment]::GetEnvironmentVariable("USERNAME", "Process")
    USERDOMAIN = [Environment]::GetEnvironmentVariable("USERDOMAIN", "Process")
    PSModulePath = [Environment]::GetEnvironmentVariable("PSModulePath", "Machine")
  }

  foreach ($key in @($environment.Keys)) {
    if ([string]::IsNullOrWhiteSpace([string]$environment[$key])) {
      $environment.Remove($key)
    }
  }
  return $environment
}

function New-IsolatedProcessEnvironment {
  param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("JavaProbe", "Bootstrap", "Platform", "Seat", "Approval", "Repair", "Psql", "Gateway", "Mailpit", "Vite")]
    [string]$Role,
    [Parameter(Mandatory = $true)]
    [string]$ExecutablePath,
    [string]$DatabaseUrl,
    [string]$DatabaseUser,
    [string]$DatabasePassword,
    [string]$DemoPassword,
    [string]$DemoInstant,
    [string]$InternalToken,
    [int]$ServerPort = 0,
    [string]$SeatUrl,
    [string]$ApprovalUrl,
    [string]$RepairUrl,
    [string]$SmtpHost,
    [int]$SmtpPort = 0,
    [bool]$SmtpAuth = $false,
    [bool]$SmtpTls = $false
  )

  $environment = New-CampusSystemEnvironment -ExecutablePath $ExecutablePath

  if ($Role -in @("JavaProbe", "Bootstrap", "Platform", "Seat", "Approval", "Repair")) {
    $environment["JAVA_HOME"] = Split-Path -Parent (Split-Path -Parent $ExecutablePath)
  }
  if ($Role -eq "JavaProbe") {
    return $environment
  }

  if ($Role -eq "Psql") {
    if ([string]::IsNullOrWhiteSpace($DatabasePassword)) {
      throw "Missing test database password."
    }
    $environment["PGPASSWORD"] = $DatabasePassword
    $environment["PGCONNECT_TIMEOUT"] = "5"
    $environment["PGPASSFILE"] = "$($environment["SystemRoot"])\System32\NUL"
    $environment["PGSERVICEFILE"] = "$($environment["SystemRoot"])\System32\NUL"
    $environment["PGSYSCONFDIR"] = "$($environment["SystemRoot"])\System32"
    return $environment
  }

  if ($Role -eq "Mailpit") {
    return $environment
  }

  if ($Role -eq "Gateway") {
    $environment["PLATFORM_PORT"] = "8091"
    $environment["SEAT_PORT"] = "8092"
    $environment["APPROVAL_PORT"] = "8093"
    $environment["REPAIR_PORT"] = "8094"
    $environment["GATEWAY_PORT"] = "18171"
    return $environment
  }

  if ($Role -eq "Vite") {
    $environment["CAMPUS_API_URL"] = "http://127.0.0.1:18171"
    return $environment
  }

  $target = Resolve-SafeTestJdbcUrl -JdbcUrl $DatabaseUrl
  $canonicalUrl = "jdbc:postgresql://$($target.Host):$($target.Port)/$($target.DatabaseName)"
  foreach ($entry in @{
    DatabaseUser = $DatabaseUser
    DatabasePassword = $DatabasePassword
  }.GetEnumerator()) {
    if ([string]::IsNullOrWhiteSpace($entry.Value)) {
      throw "Missing test database configuration."
    }
  }

  $environment["CAMPUS_DB_URL"] = $canonicalUrl
  $environment["CAMPUS_DB_USER"] = $DatabaseUser
  $environment["CAMPUS_DB_PASSWORD"] = $DatabasePassword
  $environment["SPRING_PROFILES_ACTIVE"] = "local"

  if ($Role -eq "Bootstrap") {
    if ([string]::IsNullOrWhiteSpace($DemoPassword)) {
      throw "Missing demo password."
    }
    $environment["SPRING_FLYWAY_ENABLED"] = "true"
    $environment["CAMPUS_DEMO_PASSWORD"] = $DemoPassword
    return $environment
  }

  if ([string]::IsNullOrWhiteSpace($DemoInstant) -or
      [string]::IsNullOrWhiteSpace($InternalToken) -or
      $ServerPort -le 0) {
    throw "Missing service runtime configuration."
  }
  $environment["SPRING_FLYWAY_ENABLED"] = "false"
  $environment["SERVER_ADDRESS"] = "127.0.0.1"
  $environment["SERVER_PORT"] = [string]$ServerPort
  $environment["CAMPUS_DEMO_INSTANT"] = $DemoInstant
  $environment["CAMPUS_INTERNAL_TOKEN"] = $InternalToken

  if ($Role -eq "Approval") {
    if ([string]::IsNullOrWhiteSpace($SeatUrl)) { throw "Missing service URL." }
    $environment["CAMPUS_SEAT_URL"] = $SeatUrl
  } elseif ($Role -eq "Repair") {
    if ([string]::IsNullOrWhiteSpace($SeatUrl) -or [string]::IsNullOrWhiteSpace($ApprovalUrl)) {
      throw "Missing service URL."
    }
    $environment["CAMPUS_SEAT_URL"] = $SeatUrl
    $environment["CAMPUS_APPROVAL_URL"] = $ApprovalUrl
  } elseif ($Role -eq "Platform") {
    if ([string]::IsNullOrWhiteSpace($SeatUrl) -or
        [string]::IsNullOrWhiteSpace($ApprovalUrl) -or
        [string]::IsNullOrWhiteSpace($RepairUrl) -or
        [string]::IsNullOrWhiteSpace($SmtpHost) -or
        $SmtpPort -le 0) {
      throw "Missing platform runtime configuration."
    }
    $environment["CAMPUS_SEAT_URL"] = $SeatUrl
    $environment["CAMPUS_APPROVAL_URL"] = $ApprovalUrl
    $environment["CAMPUS_REPAIR_URL"] = $RepairUrl
    $environment["CAMPUS_SMTP_HOST"] = $SmtpHost
    $environment["CAMPUS_SMTP_PORT"] = [string]$SmtpPort
    $environment["CAMPUS_SMTP_AUTH"] = if ($SmtpAuth) { "true" } else { "false" }
    $environment["CAMPUS_SMTP_TLS"] = if ($SmtpTls) { "true" } else { "false" }
  }

  return $environment
}

function ConvertTo-WindowsCommandLineArgument {
  param(
    [AllowNull()]
    [AllowEmptyString()]
    [string]$Value
  )

  if ($null -eq $Value -or $Value.Length -eq 0) {
    return '""'
  }
  if ($Value -notmatch '[\s"]') {
    return $Value
  }

  $builder = New-Object System.Text.StringBuilder
  [void]$builder.Append('"')
  $backslashes = 0
  foreach ($character in $Value.ToCharArray()) {
    if ($character -eq [char]92) {
      $backslashes++
      continue
    }
    if ($character -eq [char]34) {
      if ($backslashes -gt 0) {
        [void]$builder.Append([string]::new([char]92, (2 * $backslashes) + 1))
      } else {
        [void]$builder.Append('\')
      }
      [void]$builder.Append('"')
      $backslashes = 0
      continue
    }
    if ($backslashes -gt 0) {
      [void]$builder.Append([string]::new([char]92, $backslashes))
      $backslashes = 0
    }
    [void]$builder.Append($character)
  }
  if ($backslashes -gt 0) {
    [void]$builder.Append([string]::new([char]92, 2 * $backslashes))
  }
  [void]$builder.Append('"')
  return $builder.ToString()
}

function New-IsolatedProcessStartInfo {
  param(
    [Parameter(Mandatory = $true)]
    [string]$FileName,
    [AllowEmptyString()]
    [string]$Arguments = "",
    [Parameter(Mandatory = $true)]
    [string]$WorkingDirectory,
    [Parameter(Mandatory = $true)]
    [hashtable]$Environment
  )

  $startInfo = New-Object System.Diagnostics.ProcessStartInfo
  $startInfo.FileName = $FileName
  $startInfo.Arguments = $Arguments
  $startInfo.WorkingDirectory = $WorkingDirectory
  $startInfo.UseShellExecute = $false
  $startInfo.CreateNoWindow = $true
  $startInfo.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
  $startInfo.RedirectStandardOutput = $true
  $startInfo.RedirectStandardError = $true
  $startInfo.EnvironmentVariables.Clear()
  foreach ($entry in $Environment.GetEnumerator()) {
    $startInfo.EnvironmentVariables[[string]$entry.Key] = [string]$entry.Value
  }
  return $startInfo
}

function Invoke-IsolatedProcess {
  param(
    [Parameter(Mandatory = $true)]
    [string]$FileName,
    [AllowEmptyString()]
    [string]$Arguments = "",
    [Parameter(Mandatory = $true)]
    [string]$WorkingDirectory,
    [Parameter(Mandatory = $true)]
    [hashtable]$Environment,
    [int]$TimeoutSeconds = 30,
    [scriptblock]$ProcessExecutor,
    [switch]$AllowInheritedOutputHandles,
    [int]$OutputDrainTimeoutMilliseconds = 5000
  )

  $spec = [pscustomobject]@{
    FileName = $FileName
    Arguments = $Arguments
    WorkingDirectory = $WorkingDirectory
    Environment = $Environment
    TimeoutSeconds = $TimeoutSeconds
  }
  if ($ProcessExecutor) {
    return & $ProcessExecutor $spec
  }

  $startInfo = New-IsolatedProcessStartInfo -FileName $FileName -Arguments $Arguments `
    -WorkingDirectory $WorkingDirectory -Environment $Environment
  $process = New-Object System.Diagnostics.Process
  $process.StartInfo = $startInfo
  try {
    if (-not $process.Start()) {
      throw "Isolated process failed to start."
    }
    $stdoutTask = $process.StandardOutput.ReadToEndAsync()
    $stderrTask = $process.StandardError.ReadToEndAsync()
    if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
      try { $process.Kill() } catch { }
      $timedOutProcessExited = $process.WaitForExit(5000)
      try { $process.StandardOutput.Close() } catch { }
      try { $process.StandardError.Close() } catch { }
      if (-not $timedOutProcessExited) {
        throw "Isolated process timed out and did not exit."
      }
      throw "Isolated process timed out."
    }
    $process.WaitForExit()
    $stdoutReady = $stdoutTask.Wait($OutputDrainTimeoutMilliseconds)
    $stderrReady = $stderrTask.Wait($OutputDrainTimeoutMilliseconds)
    if (-not $stdoutReady -or -not $stderrReady) {
      try { $process.StandardOutput.Close() } catch { }
      try { $process.StandardError.Close() } catch { }
      if (-not $AllowInheritedOutputHandles) {
        throw "Isolated process output timed out."
      }
    }
    return [pscustomobject]@{
      ProcessId = $process.Id
      ExitCode = $process.ExitCode
      StdOut = if ($stdoutReady) { [string]$stdoutTask.Result } else { "" }
      StdErr = if ($stderrReady) { [string]$stderrTask.Result } else { "" }
    }
  } finally {
    $process.Dispose()
  }
}

function Resolve-JavaExecutable {
  param(
    [AllowNull()]
    [string]$JavaHome = $env:JAVA_HOME,
    [scriptblock]$PathLookup,
    [scriptblock]$VersionRunner,
    [scriptblock]$ProcessExecutor
  )

  $safeError = "Java runtime check failed. Java 21 is required."
  $candidate = $null
  if (-not [string]::IsNullOrWhiteSpace($JavaHome)) {
    try {
      $candidate = Join-Path $JavaHome "bin\java.exe"
    } catch {
      throw $safeError
    }
  } elseif ($PathLookup) {
    try {
      $candidate = & $PathLookup
    } catch {
      throw $safeError
    }
  } else {
    try {
      $command = Get-Command java.exe -CommandType Application -ErrorAction Stop
      $candidate = $command.Source
    } catch {
      throw $safeError
    }
  }

  try {
    if ([string]::IsNullOrWhiteSpace($candidate) -or
        -not (Test-Path -LiteralPath $candidate -PathType Leaf) -or
        (Split-Path -Leaf $candidate) -ine "java.exe") {
      throw $safeError
    }
    $absolutePath = (Resolve-Path -LiteralPath $candidate).Path
  } catch {
    throw $safeError
  }

  if ($VersionRunner) {
    $result = & $VersionRunner $absolutePath
  } else {
    $probeEnvironment = New-IsolatedProcessEnvironment -Role JavaProbe -ExecutablePath $absolutePath
    $result = Invoke-IsolatedProcess -FileName $absolutePath -Arguments "-version" `
      -WorkingDirectory (Split-Path -Parent $absolutePath) -Environment $probeEnvironment `
      -TimeoutSeconds 15 -ProcessExecutor $ProcessExecutor
  }

  if ($null -eq $result -or $result.ExitCode -ne 0) {
    throw $safeError
  }
  $lines = @(
    (([string]$result.StdOut) + "`n" + ([string]$result.StdErr)) -split "\r?\n" |
      Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
  )
  if ($lines.Count -eq 0) {
    throw $safeError
  }
  try {
    $major = Get-JavaMajorVersion -VersionInfo $lines[0]
  } catch {
    throw $safeError
  }
  if ($major -ne 21) {
    throw $safeError
  }
  return [pscustomobject]@{
    ExecutablePath = $absolutePath
    MajorVersion = $major
    VersionLine = $lines[0]
  }
}

function Test-DatabaseIdentity {
  param(
    [Parameter(Mandatory = $true)]
    $ProcessResult,
    [string]$ExpectedHost = "127.0.0.1",
    [int]$ExpectedPort = 5432,
    [string]$ExpectedDatabase = "campus_smoke"
  )

  $safeError = "Database identity verification failed."
  if ($null -eq $ProcessResult -or $ProcessResult.ExitCode -ne 0) {
    throw $safeError
  }
  $lines = @(
    ([string]$ProcessResult.StdOut) -split "\r?\n" |
      Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
  )
  if ($lines.Count -ne 1) {
    throw $safeError
  }
  $fields = $lines[0].Split("|")
  if ($fields.Count -ne 3 -or
      $fields[0] -cne $ExpectedDatabase -or
      $fields[1] -cne $ExpectedHost -or
      $fields[2] -cne [string]$ExpectedPort) {
    throw $safeError
  }
  return [pscustomobject]@{
    DatabaseName = $fields[0]
    Host = $fields[1]
    Port = [int]$fields[2]
  }
}

function Assert-DatabaseWriteAuthorization {
  param([switch]$AllowDatabaseWrites)
  if (-not $AllowDatabaseWrites) {
    throw "Database writes are disabled. Pass -AllowDatabaseWrites only after explicit approval."
  }
}

function Assert-BackendReuseDisabled {
  throw "ReuseCurrent is disabled until trusted service identity verification is implemented."
}

function Assert-BackendPortsAvailable {
  param(
    [object[]]$Listeners = @(),
    [int[]]$Ports = @(8091, 8092, 8093, 8094, 18171)
  )
  foreach ($listener in $Listeners) {
    if ($listener -and $Ports -contains [int]$listener.LocalPort) {
      throw "A verification backend port is already occupied."
    }
  }
}

function Test-TcpPortBindable {
  param(
    [Parameter(Mandatory = $true)]
    [int]$Port
  )
  $listener = $null
  try {
    $listener = New-Object System.Net.Sockets.TcpListener([Net.IPAddress]::Loopback, $Port)
    $listener.Start()
    return $true
  } catch [System.Net.Sockets.SocketException] {
    return $false
  } finally {
    if ($listener) {
      try { $listener.Stop() } catch { }
    }
  }
}

function Assert-BackendPortsBindable {
  param(
    [int[]]$Ports = @(8091, 8092, 8093, 8094, 18171)
  )
  foreach ($port in $Ports) {
    if (-not (Test-TcpPortBindable -Port $port)) {
      throw "A verification backend port is already occupied."
    }
  }
}

function Assert-VitePortAvailable {
  param(
    [object[]]$Listeners = @(),
    [switch]$Probe
  )
  foreach ($listener in $Listeners) {
    if ($listener -and [int]$listener.LocalPort -eq 5176) {
      throw "Port 5176 is occupied by a process not started by this verification run."
    }
  }
  if ($Probe -and -not (Test-TcpPortBindable -Port 5176)) {
    throw "Port 5176 is occupied by a process not started by this verification run."
  }
}

function New-ProcessIdentity {
  param(
    [Parameter(Mandatory = $true)]
    [System.Diagnostics.Process]$Process
  )
  try {
    $Process.Refresh()
    $startTime = $Process.StartTime.ToUniversalTime().ToString("o")
    $executablePath = [IO.Path]::GetFullPath([CampusProcessOwnership]::GetProcessImagePath($Process.Handle))
    if ($Process.Id -le 0 -or
        [string]::IsNullOrWhiteSpace($startTime) -or
        [string]::IsNullOrWhiteSpace($Process.ProcessName) -or
        [string]::IsNullOrWhiteSpace($executablePath)) {
      throw "Invalid process identity."
    }
    return [pscustomobject]@{
      pid = $Process.Id
      startTimeUtc = $startTime
      processName = $Process.ProcessName
      executablePath = $executablePath
    }
  } catch {
    throw "Unable to capture process identity."
  }
}

function Assert-ProcessIdentity {
  param(
    [Parameter(Mandatory = $true)]
    $Identity,
    [switch]$AllowAdditionalProperties
  )
  $processId = 0
  $startTime = $null
  if ($null -eq $Identity -or
      -not [int]::TryParse([string]$Identity.pid, [ref]$processId) -or
      $processId -le 0 -or
      [string]::IsNullOrWhiteSpace([string]$Identity.startTimeUtc) -or
      [string]::IsNullOrWhiteSpace([string]$Identity.processName) -or
      [string]::IsNullOrWhiteSpace([string]$Identity.executablePath)) {
    throw "Invalid process identity."
  }
  if (-not $AllowAdditionalProperties) {
    $propertyNames = @($Identity.PSObject.Properties.Name | Sort-Object)
    $baseNames = @("executablePath", "pid", "processName", "startTimeUtc")
    $markerNames = @("executablePath", "ownershipMarker", "pid", "processName", "startTimeUtc")
    $handoffNames = @("executablePath", "handoffPath", "ownershipMarker", "pid", "processName", "startTimeUtc")
    $baseNames = @($baseNames | Sort-Object)
    $markerNames = @($markerNames | Sort-Object)
    $handoffNames = @($handoffNames | Sort-Object)
    if (($propertyNames -join "`n") -cne ($baseNames -join "`n") -and
        ($propertyNames -join "`n") -cne ($markerNames -join "`n") -and
        ($propertyNames -join "`n") -cne ($handoffNames -join "`n")) {
      throw "Invalid process identity."
    }
  }
  $ownershipMarker = $null
  if ($Identity.PSObject.Properties["ownershipMarker"]) {
    $ownershipMarker = [string]$Identity.ownershipMarker
    if ([string]::IsNullOrWhiteSpace($ownershipMarker) -or
        -not [regex]::IsMatch(
          $ownershipMarker,
          '\Aevent:Local\\CampusVerifyOwned_(?:[0-9a-f]{32}_)?[0-9a-f]{32}\z',
          [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
        )) {
      throw "Invalid process identity."
    }
  }
  try {
    $startTime = [DateTimeOffset]::Parse(
      [string]$Identity.startTimeUtc,
      [Globalization.CultureInfo]::InvariantCulture,
      [Globalization.DateTimeStyles]::RoundtripKind
    ).UtcDateTime.ToString("o")
  } catch {
    throw "Invalid process identity."
  }
  $verified = [pscustomobject]@{
    pid = $processId
    startTimeUtc = $startTime
    processName = [string]$Identity.processName
    executablePath = [IO.Path]::GetFullPath([string]$Identity.executablePath)
  }
  if ($ownershipMarker) {
    $verified | Add-Member -NotePropertyName ownershipMarker -NotePropertyValue $ownershipMarker
  }
  if ($Identity.PSObject.Properties["handoffPath"]) {
    $handoffPath = [string]$Identity.handoffPath
    if ([string]::IsNullOrWhiteSpace($handoffPath)) {
      throw "Invalid process identity."
    }
    $verified | Add-Member -NotePropertyName handoffPath -NotePropertyValue ([IO.Path]::GetFullPath($handoffPath))
  }
  return $verified
}

function Test-ProcessIdentity {
  param(
    [Parameter(Mandatory = $true)]
    $Identity
  )
  $process = $null
  try {
    $expected = Assert-ProcessIdentity -Identity $Identity
    $process = Get-Process -Id $expected.pid -ErrorAction SilentlyContinue
    if (-not $process) {
      return $false
    }
    $actual = New-ProcessIdentity -Process $process
    if ($expected.PSObject.Properties["ownershipMarker"] -and
        -not [CampusProcessOwnership]::ProcessHoldsOwnershipMarker(
          $process.Handle,
          [string]$expected.ownershipMarker
        )) {
      return $false
    }
    return $actual.startTimeUtc -ceq $expected.startTimeUtc -and
      $actual.processName -ieq $expected.processName -and
      $actual.executablePath -ieq $expected.executablePath
  } catch {
    return $false
  } finally {
    if ($process) {
      $process.Dispose()
    }
  }
}

function Stop-VerifiedProcessIdentity {
  param(
    [Parameter(Mandatory = $true)]
    $Identity
  )
  $expected = Assert-ProcessIdentity -Identity $Identity
  $process = Get-Process -Id $expected.pid -ErrorAction SilentlyContinue
  if (-not $process) {
    return [pscustomobject]@{ Identity = $expected; Stopped = $false }
  }
  try {
    $actual = New-ProcessIdentity -Process $process
    if ($actual.startTimeUtc -cne $expected.startTimeUtc -or
        $actual.processName -ine $expected.processName -or
        $actual.executablePath -ine $expected.executablePath) {
      throw "Refusing to stop a process whose identity no longer matches."
    }
    if ($expected.PSObject.Properties["ownershipMarker"] -and
        -not [CampusProcessOwnership]::ProcessHoldsOwnershipMarker(
          $process.Handle,
          [string]$expected.ownershipMarker
        )) {
      throw "Refusing to stop a process whose ownership marker could not be verified."
    }
    try {
      $process.Kill()
    } catch {
      $process.Refresh()
      if (-not $process.HasExited) {
        throw
      }
    }
    if (-not $process.WaitForExit(5000)) {
      throw "Owned process did not exit after termination."
    }
  } finally {
    $process.Dispose()
  }
  return [pscustomobject]@{ Identity = $expected; Stopped = $true }
}

function Stop-VerifiedProcessIdentities {
  param(
    [object[]]$Identities = @()
  )
  $results = @()
  $failures = @()
  for ($index = $Identities.Count - 1; $index -ge 0; $index--) {
    try {
      $results += Stop-VerifiedProcessIdentity -Identity $Identities[$index]
    } catch {
      $failures += $_
    }
  }
  foreach ($result in $results) {
    Write-Output $result
  }
  if ($failures.Count -gt 0) {
    throw "Owned process rollback could not be verified for every process."
  }
}

function Resolve-ViteLaunchPrerequisites {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Root,
    [scriptblock]$NodeLookup
  )
  $frontend = Join-Path $Root "frontend"
  $viteScript = Join-Path $frontend "node_modules/vite/bin/vite.js"
  if (-not (Test-Path -LiteralPath $viteScript -PathType Leaf)) {
    throw "frontend/node_modules/vite is missing. Run npm.cmd ci in frontend once; this helper does not install dependencies."
  }
  $nodePath = $null
  if ($NodeLookup) {
    $nodePath = & $NodeLookup
  } else {
    $nodeCommand = Get-Command node.exe -CommandType Application -ErrorAction SilentlyContinue
    if ($nodeCommand) {
      $nodePath = $nodeCommand.Source
    }
  }
  if ([string]::IsNullOrWhiteSpace($nodePath) -or
      -not (Test-Path -LiteralPath $nodePath -PathType Leaf) -or
      (Split-Path -Leaf $nodePath) -ine "node.exe") {
    throw "node.exe is required to launch verification Vite."
  }
  return [pscustomobject]@{
    FrontendDirectory = $frontend
    ViteScriptPath = (Resolve-Path -LiteralPath $viteScript).Path
    NodePath = (Resolve-Path -LiteralPath $nodePath).Path
  }
}

function Write-ProcessIdentityFile {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path,
    [Parameter(Mandatory = $true)]
    $Identity
  )
  $expected = Assert-ProcessIdentity -Identity $Identity
  $directory = Split-Path -Parent $Path
  if ([string]::IsNullOrWhiteSpace($directory)) {
    throw "Invalid process identity path."
  }
  if (Test-Path -LiteralPath $Path -PathType Container) {
    throw "Process identity path must be a file."
  }
  New-Item -ItemType Directory -Force -Path $directory | Out-Null
  $temporaryPath = Join-Path $directory ("." + [guid]::NewGuid().ToString("N") + ".identity.tmp")
  try {
    [IO.File]::WriteAllText(
      $temporaryPath,
      ($expected | ConvertTo-Json -Compress),
      [Text.UTF8Encoding]::new($false)
    )
    Move-Item -LiteralPath $temporaryPath -Destination $Path -Force
  } finally {
    if (Test-Path -LiteralPath $temporaryPath) {
      Remove-Item -LiteralPath $temporaryPath -Force -ErrorAction SilentlyContinue
    }
  }
}

function Read-ProcessIdentityFile {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path,
    [switch]$AllowAdditionalProperties
  )
  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
    throw "Process identity file is missing."
  }
  try {
    $item = Get-Item -LiteralPath $Path -ErrorAction Stop
    if ($item.Length -le 0 -or $item.Length -gt 16384) {
      throw "Invalid process identity file."
    }
    return Assert-ProcessIdentity -Identity (Get-Content -Raw -Encoding utf8 $Path | ConvertFrom-Json) `
      -AllowAdditionalProperties:$AllowAdditionalProperties
  } catch {
    throw "Invalid process identity file."
  }
}

function Start-IsolatedDetachedProcess {
  param(
    [Parameter(Mandatory = $true)]
    [string]$FileName,
    [AllowEmptyString()]
    [string]$Arguments = "",
    [Parameter(Mandatory = $true)]
    [string]$WorkingDirectory,
    [Parameter(Mandatory = $true)]
    [hashtable]$Environment,
    [Parameter(Mandatory = $true)]
    [string]$OutputPath,
    [Parameter(Mandatory = $true)]
    [string]$ErrorPath,
    [string]$LauncherPath = (Join-Path $PSScriptRoot "start-isolated-child.ps1"),
    [string]$IdentityPath = "",
    [string]$RunId = "",
    [string]$RepoRoot = "",
    [int]$LauncherTimeoutSeconds = 30,
    [int]$LauncherPreIdentityDelayMilliseconds = 0,
    [int]$LauncherPostStartDelayMilliseconds = 0
  )

  if (-not (Test-Path -LiteralPath $LauncherPath -PathType Leaf)) {
    throw "Missing isolated process launcher."
  }
  $normalizedRunId = ""
  if (-not [string]::IsNullOrWhiteSpace($RunId)) {
    $parsedRunId = [guid]::Empty
    if (-not [guid]::TryParse($RunId, [ref]$parsedRunId)) {
      throw "Invalid verification run identifier."
    }
    $normalizedRunId = $parsedRunId.ToString("N")
  }
  $outputDirectory = Split-Path -Parent $OutputPath
  $errorDirectory = Split-Path -Parent $ErrorPath
  if ([string]::IsNullOrWhiteSpace($outputDirectory) -or
      [string]::IsNullOrWhiteSpace($errorDirectory)) {
    throw "Invalid isolated child log path."
  }
  New-Item -ItemType Directory -Force -Path $outputDirectory | Out-Null
  New-Item -ItemType Directory -Force -Path $errorDirectory | Out-Null
  $autoIdentity = [string]::IsNullOrWhiteSpace($IdentityPath)
  $identityPath = if ($autoIdentity) {
    Join-Path $outputDirectory ("child-" + [guid]::NewGuid().ToString("N") + ".identity.json")
  } else {
    [IO.Path]::GetFullPath($IdentityPath)
  }
  $identityDirectory = Split-Path -Parent $identityPath
  if ([string]::IsNullOrWhiteSpace($identityDirectory)) {
    throw "Invalid isolated child identity path."
  }
  New-Item -ItemType Directory -Force -Path $identityDirectory | Out-Null
  $wrapperEnvironment = New-Object System.Collections.Hashtable -ArgumentList @([StringComparer]::Ordinal)
  foreach ($entry in $Environment.GetEnumerator()) {
    $wrapperEnvironment[$entry.Key] = $entry.Value
  }
  $wrapperEnvironment["CAMPUS_CHILD_EXE"] = $FileName
  $wrapperEnvironment["CAMPUS_CHILD_ARGUMENTS"] = $Arguments
  $wrapperEnvironment["CAMPUS_CHILD_WORKDIR"] = $WorkingDirectory
  $wrapperEnvironment["CAMPUS_CHILD_OUT"] = $OutputPath
  $wrapperEnvironment["CAMPUS_CHILD_ERR"] = $ErrorPath
  $wrapperEnvironment["CAMPUS_CHILD_IDENTITY"] = $identityPath
  if (-not [string]::IsNullOrWhiteSpace($normalizedRunId)) {
    $wrapperEnvironment["CAMPUS_CHILD_RUN_ID"] = $normalizedRunId
  }
  if (-not [string]::IsNullOrWhiteSpace($RepoRoot)) {
    $wrapperEnvironment["CAMPUS_CHILD_REPO_ROOT"] = Get-NormalizedCampusRoot -Root $RepoRoot
  }
  $wrapperEnvironment["CAMPUS_CHILD_PRE_IDENTITY_DELAY_MS"] = [string]$LauncherPreIdentityDelayMilliseconds
  $wrapperEnvironment["CAMPUS_CHILD_POST_START_DELAY_MS"] = [string]$LauncherPostStartDelayMilliseconds

  $powershell = Join-Path $PSHOME "powershell.exe"
  $launcherArguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " +
    (ConvertTo-WindowsCommandLineArgument $LauncherPath)
  try {
    $result = Invoke-IsolatedProcess -FileName $powershell -Arguments $launcherArguments `
      -WorkingDirectory $WorkingDirectory -Environment $wrapperEnvironment `
      -TimeoutSeconds $LauncherTimeoutSeconds -AllowInheritedOutputHandles `
      -OutputDrainTimeoutMilliseconds 500
  } catch {
    $launcherFailure = $_
    if (Test-Path -LiteralPath $identityPath -PathType Leaf) {
      try {
        $recoveredIdentity = Read-ProcessIdentityFile -Path $identityPath -AllowAdditionalProperties
        Stop-VerifiedProcessIdentity -Identity $recoveredIdentity | Out-Null
        if ($autoIdentity) {
          Remove-Item -LiteralPath $identityPath -Force -ErrorAction SilentlyContinue
        }
      } catch {
        throw "Isolated child launcher timed out and ownership recovery could not be verified."
      }
    }
    throw $launcherFailure
  }
  if ($result.ExitCode -ne 0) {
    if (Test-Path -LiteralPath $identityPath -PathType Leaf) {
      try {
        $recoveredIdentity = Read-ProcessIdentityFile -Path $identityPath -AllowAdditionalProperties
        Stop-VerifiedProcessIdentity -Identity $recoveredIdentity | Out-Null
        if ($autoIdentity) {
          Remove-Item -LiteralPath $identityPath -Force -ErrorAction SilentlyContinue
        }
      } catch {
        throw "Isolated child launcher failed and ownership recovery could not be verified."
      }
    }
    if (([string]$result.StdErr).Contains("Isolated child exited before identity verification.")) {
      throw "Isolated child exited before identity verification."
    }
    throw "Isolated child launcher failed."
  }

  $identity = $null
  try {
    $identity = Read-ProcessIdentityFile -Path $identityPath
    if (-not [string]::IsNullOrWhiteSpace($normalizedRunId)) {
      $expectedPrefix = "event:Local\CampusVerifyOwned_${normalizedRunId}_"
      if (-not $identity.PSObject.Properties["ownershipMarker"] -or
          -not ([string]$identity.ownershipMarker).StartsWith($expectedPrefix, [StringComparison]::Ordinal)) {
        throw "Isolated child launcher returned an ownership marker bound to another run."
      }
    }
    $reportedIdentityText = ([string]$result.StdOut).Trim()
    if (-not [string]::IsNullOrWhiteSpace($reportedIdentityText)) {
      $reportedIdentity = Assert-ProcessIdentity -Identity ($reportedIdentityText | ConvertFrom-Json)
      if ($reportedIdentity.pid -ne $identity.pid -or
          $reportedIdentity.startTimeUtc -cne $identity.startTimeUtc -or
          $reportedIdentity.processName -ine $identity.processName -or
          $reportedIdentity.executablePath -ine $identity.executablePath -or
          [string]$reportedIdentity.ownershipMarker -cne [string]$identity.ownershipMarker) {
        throw "Isolated child launcher returned inconsistent identity."
      }
    }
  } catch {
    $recovered = $false
    if (Test-Path -LiteralPath $identityPath -PathType Leaf) {
      try {
        $recoveredIdentity = Read-ProcessIdentityFile -Path $identityPath -AllowAdditionalProperties
        Stop-VerifiedProcessIdentity -Identity $recoveredIdentity | Out-Null
        $recovered = $true
      } catch { }
    }
    if ($autoIdentity -and $recovered -and (Test-Path -LiteralPath $identityPath -PathType Leaf)) {
      Remove-Item -LiteralPath $identityPath -Force -ErrorAction SilentlyContinue
    }
    throw "Isolated child launcher returned no valid structured identity."
  }
  Start-Sleep -Milliseconds 250
  if (-not (Test-ProcessIdentity -Identity $identity)) {
    if ($autoIdentity -and (Test-Path -LiteralPath $identityPath -PathType Leaf)) {
      Remove-Item -LiteralPath $identityPath -Force -ErrorAction SilentlyContinue
    }
    throw "Isolated child exited before identity verification."
  }
  $handoffPath = $null
  if (-not [string]::IsNullOrWhiteSpace($normalizedRunId) -and
      -not [string]::IsNullOrWhiteSpace($RepoRoot)) {
    try {
      $handoffPath = Join-Path $outputDirectory ("handoff-$normalizedRunId-$($identity.pid).json")
      $handoffRecord = Read-CampusHandoffFile -Path $handoffPath -ExpectedRepoRoot $RepoRoot
      if ($handoffRecord.RunId -cne $normalizedRunId -or
          $handoffRecord.Identity.pid -ne $identity.pid -or
          $handoffRecord.Identity.startTimeUtc -cne $identity.startTimeUtc -or
          $handoffRecord.Identity.executablePath -ine $identity.executablePath -or
          [string]$handoffRecord.Identity.ownershipMarker -cne [string]$identity.ownershipMarker) {
        throw "Isolated child handoff record does not match the launched identity."
      }
      $identity | Add-Member -NotePropertyName handoffPath -NotePropertyValue $handoffPath -Force
    } catch {
      try { Stop-VerifiedProcessIdentity -Identity $identity | Out-Null } catch { }
      throw "Unable to persist isolated process handoff record."
    }
  }
  if ($autoIdentity -and (Test-Path -LiteralPath $identityPath -PathType Leaf)) {
    Remove-Item -LiteralPath $identityPath -Force -ErrorAction SilentlyContinue
  }
  return $identity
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

function Test-SpringHealth([string]$url, [int]$timeout = 3) {
  try {
    $response = Invoke-WebRequest -UseBasicParsing -Uri $url -TimeoutSec $timeout
    if ([int]$response.StatusCode -lt 200 -or [int]$response.StatusCode -ge 300) {
      return $false
    }
    $content = $response.Content
    if ($content -is [byte[]]) {
      $content = [Text.Encoding]::UTF8.GetString($content)
    } else {
      $content = [string]$content
    }
    $health = $content | ConvertFrom-Json -ErrorAction Stop
    $status = $health.PSObject.Properties["status"]
    return $null -ne $status -and [string]$status.Value -ceq "UP"
  } catch {
    return $false
  }
}

function Wait-SpringHealth([string]$url, [int]$seconds = 60) {
  $deadline = (Get-Date).AddSeconds($seconds)
  while ((Get-Date) -lt $deadline) {
    if (Test-SpringHealth $url 2) { return $true }
    Start-Sleep -Milliseconds 500
  }
  return $false
}

function Get-ProcessStartTime($process) {
  try { return $process.StartTime.ToUniversalTime().ToString("o") } catch { return $null }
}
