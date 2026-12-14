$ErrorActionPreference = "Stop"

$script:CampusBusinessSchemaVersion = 1
$script:CampusBusinessOwner = "verify-campus-resource-platform-business"

function Get-CampusBusinessManifestPath {
  param(
    [Parameter(Mandatory = $true)]
    [string]$StatePath
  )
  return [IO.Path]::GetFullPath($StatePath) + ".business.json"
}

function Get-CampusBusinessObservationsPath {
  param(
    [Parameter(Mandatory = $true)]
    [string]$StatePath
  )
  return [IO.Path]::GetFullPath($StatePath) + ".business-observations.jsonl"
}

function Get-CampusFileSha256 {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path
  )
  $sha = [Security.Cryptography.SHA256]::Create()
  try {
    $stream = [IO.File]::OpenRead($Path)
    try {
      $hash = $sha.ComputeHash($stream)
    } finally {
      $stream.Dispose()
    }
    return (($hash | ForEach-Object { $_.ToString("x2") }) -join "")
  } finally {
    $sha.Dispose()
  }
}

function ConvertTo-CampusBusinessInventoryRecords {
  param(
    [Parameter(Mandatory = $true)]
    $Inventory
  )

  $required = @(
    "repairOrders",
    "repairSteps",
    "repairCommands",
    "repairEscalations",
    "roomApplications",
    "applicationSteps",
    "reservations",
    "roomHolds",
    "repairBlocks",
    "affectedApplications",
    "holdAttempts",
    "cancelledSources",
    "notifications",
    "foreignReferences",
    "finalizedAuditCount"
  )
  $names = @(Get-CampusObjectPropertyNames -Value $Inventory)
  if ($names.Count -ne $required.Count -or
      @($required | Where-Object { $names -cnotcontains $_ }).Count -gt 0) {
    throw "Invalid business inventory."
  }

  $records = [ordered]@{
    repairOrders = @($Inventory.repairOrders | Where-Object { $null -ne $_ } | ForEach-Object {
      [ordered]@{
        id = [string]$_.id
        reference = [string]$_.reference
        status = [string]$_.status
      }
    })
    repairSteps = @($Inventory.repairSteps | Where-Object { $null -ne $_ } | ForEach-Object {
      [long]$_
    })
    repairCommands = @($Inventory.repairCommands | Where-Object { $null -ne $_ } | ForEach-Object {
      [ordered]@{
        orderId = [string]$_.orderId
        operation = [string]$_.operation
        completed = [bool]$_.completed
      }
    })
    repairEscalations = @($Inventory.repairEscalations | Where-Object { $null -ne $_ } | ForEach-Object {
      [ordered]@{
        orderId = [string]$_.orderId
        cycle = [int]$_.cycle
        notified = [bool]$_.notified
      }
    })
    roomApplications = @($Inventory.roomApplications | Where-Object { $null -ne $_ } | ForEach-Object {
      [ordered]@{
        id = [string]$_.id
        reference = [string]$_.reference
        status = [string]$_.status
      }
    })
    applicationSteps = @($Inventory.applicationSteps | Where-Object { $null -ne $_ } | ForEach-Object {
      [long]$_
    })
    reservations = @($Inventory.reservations | Where-Object { $null -ne $_ } | ForEach-Object {
      [ordered]@{
        id = [string]$_.id
        reference = [string]$_.reference
        status = [string]$_.status
      }
    })
    roomHolds = @($Inventory.roomHolds | Where-Object { $null -ne $_ } | ForEach-Object {
      [ordered]@{
        applicationId = [string]$_.applicationId
        roomId = [string]$_.roomId
        released = [bool]$_.released
      }
    })
    repairBlocks = @($Inventory.repairBlocks | Where-Object { $null -ne $_ } | ForEach-Object {
      [ordered]@{
        ticketId = [string]$_.ticketId
        roomId = [string]$_.roomId
        released = [bool]$_.released
      }
    })
    affectedApplications = @($Inventory.affectedApplications | Where-Object { $null -ne $_ } | ForEach-Object {
      [ordered]@{
        ticketId = [string]$_.ticketId
        applicationId = [string]$_.applicationId
      }
    })
    holdAttempts = @($Inventory.holdAttempts | Where-Object { $null -ne $_ } | ForEach-Object {
      [ordered]@{
        attemptId = [string]$_.attemptId
        applicationId = [string]$_.applicationId
        roomId = [string]$_.roomId
      }
    })
    cancelledSources = @($Inventory.cancelledSources | Where-Object { $null -ne $_ } | ForEach-Object {
      [ordered]@{
        kind = [string]$_.kind
        sourceId = [string]$_.sourceId
        roomId = [string]$_.roomId
      }
    })
    notifications = @($Inventory.notifications | Where-Object { $null -ne $_ } | ForEach-Object {
      [ordered]@{
        id = [long]$_.id
        businessKey = [string]$_.businessKey
        status = [string]$_.status
      }
    })
  }
  $foreign = @($Inventory.foreignReferences | Where-Object { $null -ne $_ } | ForEach-Object {
    [ordered]@{
      type = [string]$_.type
      id = [string]$_.id
      reason = [string]$_.reason
    }
  })
  return [pscustomobject]@{
    Records = $records
    ForeignReferences = $foreign
    FinalizedAuditCount = [int]$Inventory.finalizedAuditCount
  }
}

function Read-CampusBusinessObservations {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path
  )
  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
    return @()
  }
  $item = Get-Item -LiteralPath $Path -ErrorAction Stop
  if ($item.Length -gt 1048576) {
    throw "Invalid business observations."
  }
  $observations = @()
  $seen = New-Object System.Collections.Hashtable -ArgumentList @([StringComparer]::Ordinal)
  $lineNumber = 0
  foreach ($line in Get-Content -Encoding utf8 -LiteralPath $Path) {
    $lineNumber++
    if ([string]::IsNullOrWhiteSpace($line)) {
      continue
    }
    try {
      $value = $line | ConvertFrom-Json -ErrorAction Stop
      $kind = [string]$value.kind
      $id = [string]$value.id
      $reference = [string]$value.reference
      $label = if ($value.PSObject.Properties["label"]) { [string]$value.label } else { "" }
      $parsedId = [guid]::Empty
      $allowedKinds = @("repair", "roomApplication", "reservation")
      if ($allowedKinds -cnotcontains $kind -or
          -not [guid]::TryParse($id, [ref]$parsedId) -or
          $id -cne $parsedId.ToString() -or
          [string]::IsNullOrWhiteSpace($reference) -or
          $reference.Length -gt 80 -or
          $reference -match "[\r\n]" -or
          $label.Length -gt 80 -or
          $label -match "[\r\n]") {
        throw "Invalid observation."
      }
      $key = "$kind|$($parsedId.ToString())"
      if ($seen.ContainsKey($key)) {
        throw "Duplicate observation."
      }
      $seen[$key] = $true
      $observations += [ordered]@{
        kind = $kind
        id = $parsedId.ToString()
        reference = $reference
        label = $label
      }
    } catch {
      throw "Invalid business observation at line $lineNumber."
    }
  }
  return $observations
}

function Assert-CampusBusinessObservationsOwned {
  param(
    [Parameter(Mandatory = $true)]
    [AllowEmptyCollection()]
    [object[]]$Observations,
    [Parameter(Mandatory = $true)]
    $Records
  )
  $repairById = @{}
  foreach ($record in @($Records.repairOrders)) {
    $repairById[([string]$record.id).ToLowerInvariant()] = [string]$record.reference
  }
  $applicationById = @{}
  foreach ($record in @($Records.roomApplications)) {
    $applicationById[([string]$record.id).ToLowerInvariant()] = [string]$record.reference
  }
  $reservationById = @{}
  foreach ($record in @($Records.reservations)) {
    $reservationById[([string]$record.id).ToLowerInvariant()] = [string]$record.reference
  }
  foreach ($observation in $Observations) {
    $id = ([string]$observation.id).ToLowerInvariant()
    $actual = switch ([string]$observation.kind) {
      "repair" { $repairById[$id] }
      "roomApplication" { $applicationById[$id] }
      "reservation" { $reservationById[$id] }
      default { $null }
    }
    if ($null -eq $actual -or [string]$actual -cne [string]$observation.reference) {
      throw "A recorded business observation is not owned by this run."
    }
  }
}

function New-CampusBusinessPlan {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Root,
    [Parameter(Mandatory = $true)]
    [string]$StatePath,
    [Parameter(Mandatory = $true)]
    $FixtureManifest
  )
  $fixtureManifestPath = Get-CampusFixtureManifestPath -StatePath $StatePath
  return [ordered]@{
    runId = [string]$FixtureManifest.runId
    repoRoot = Get-NormalizedCampusRoot -Root $Root
    targetDatabase = [ordered]@{
      host = [string]$FixtureManifest.targetDatabase.host
      port = [int]$FixtureManifest.targetDatabase.port
      databaseName = [string]$FixtureManifest.targetDatabase.databaseName
    }
    fixture = [ordered]@{
      manifestPath = $fixtureManifestPath
      manifestSha256 = Get-CampusFileSha256 -Path $fixtureManifestPath
      usernames = @($FixtureManifest.accounts | ForEach-Object { [string]$_.username })
      roomId = [string]$FixtureManifest.room.id
      seatIds = @($FixtureManifest.room.seatIds)
      building = [string]$FixtureManifest.room.building
    }
  }
}

function New-CampusBusinessManifest {
  param(
    [Parameter(Mandatory = $true)]
    $Plan,
    [Parameter(Mandatory = $true)]
    $InventoryRecords,
    [object[]]$ForeignReferences = @(),
    [object[]]$Observations = @(),
    [ValidateSet("INVENTORIED", "FINALIZING")]
    [string]$Lifecycle = "INVENTORIED"
  )
  $foreign = @($ForeignReferences | Where-Object { $null -ne $_ })
  $observed = @($Observations | Where-Object { $null -ne $_ })
  return [ordered]@{
    schemaVersion = $script:CampusBusinessSchemaVersion
    owner = $script:CampusBusinessOwner
    runId = [string]$Plan.runId
    repoRoot = [string]$Plan.repoRoot
    createdAtUtc = [DateTime]::UtcNow.ToString("o")
    lifecycle = $Lifecycle
    targetDatabase = [ordered]@{
      host = [string]$Plan.targetDatabase.host
      port = [int]$Plan.targetDatabase.port
      databaseName = [string]$Plan.targetDatabase.databaseName
    }
    fixture = [ordered]@{
      manifestPath = [string]$Plan.fixture.manifestPath
      manifestSha256 = [string]$Plan.fixture.manifestSha256
      usernames = @($Plan.fixture.usernames)
      roomId = [string]$Plan.fixture.roomId
      seatIds = @($Plan.fixture.seatIds)
      building = [string]$Plan.fixture.building
    }
    cleanupEligible = $foreign.Count -eq 0
    finalizedAuditCount = [int]$InventoryRecords.FinalizedAuditCount
    records = $InventoryRecords.Records
    foreignReferences = $foreign
    observations = $observed
  }
}

function Assert-CampusBusinessManifest {
  param(
    [Parameter(Mandatory = $true)]
    $Manifest,
    [Parameter(Mandatory = $true)]
    $Plan,
    [string[]]$AllowedLifecycles = @("INVENTORIED", "FINALIZING")
  )
  $names = @(Get-CampusObjectPropertyNames -Value $Manifest)
  $expectedNames = @(
    "schemaVersion", "owner", "runId", "repoRoot", "createdAtUtc", "lifecycle",
    "targetDatabase", "fixture", "cleanupEligible", "finalizedAuditCount", "records", "foreignReferences",
    "observations"
  )
  if ($names.Count -ne $expectedNames.Count -or
      @($expectedNames | Where-Object { $names -cnotcontains $_ }).Count -gt 0 -or
      ($Manifest.schemaVersion -isnot [int] -and $Manifest.schemaVersion -isnot [long]) -or
      [int]$Manifest.schemaVersion -ne $script:CampusBusinessSchemaVersion -or
      [string]$Manifest.owner -cne $script:CampusBusinessOwner -or
      [string]$Manifest.runId -cne [string]$Plan.runId -or
      (Get-NormalizedCampusRoot -Root ([string]$Manifest.repoRoot)) -ine [string]$Plan.repoRoot -or
      $AllowedLifecycles -cnotcontains [string]$Manifest.lifecycle -or
      $Manifest.cleanupEligible -isnot [bool] -or
      ($Manifest.finalizedAuditCount -isnot [int] -and $Manifest.finalizedAuditCount -isnot [long]) -or
      [int]$Manifest.finalizedAuditCount -lt 0) {
    throw "Invalid or untrusted business manifest."
  }
  [void](Assert-CampusTimestamp -Value ([string]$Manifest.createdAtUtc))
  $targetNames = @("host", "port", "databaseName")
  if ((@(Get-CampusObjectPropertyNames -Value $Manifest.targetDatabase) -join "`n") -cne ($targetNames -join "`n") -or
      [string]$Manifest.targetDatabase.host -cne [string]$Plan.targetDatabase.host -or
      [int]$Manifest.targetDatabase.port -ne [int]$Plan.targetDatabase.port -or
      [string]$Manifest.targetDatabase.databaseName -cne [string]$Plan.targetDatabase.databaseName) {
    throw "Invalid or untrusted business manifest."
  }
  $fixtureNames = @("manifestPath", "manifestSha256", "usernames", "roomId", "seatIds", "building")
  if ((@(Get-CampusObjectPropertyNames -Value $Manifest.fixture) -join "`n") -cne ($fixtureNames -join "`n") -or
      [IO.Path]::GetFullPath([string]$Manifest.fixture.manifestPath) -ine [IO.Path]::GetFullPath([string]$Plan.fixture.manifestPath) -or
      [string]$Manifest.fixture.manifestSha256 -cne [string]$Plan.fixture.manifestSha256 -or
      (@($Manifest.fixture.usernames) -join "`n") -cne (@($Plan.fixture.usernames) -join "`n") -or
      [string]$Manifest.fixture.roomId -cne [string]$Plan.fixture.roomId -or
      (@($Manifest.fixture.seatIds) -join "`n") -cne (@($Plan.fixture.seatIds) -join "`n") -or
      [string]$Manifest.fixture.building -cne [string]$Plan.fixture.building) {
    throw "Invalid or untrusted business manifest."
  }
  $normalizedInventory = ConvertTo-CampusBusinessInventoryRecords -Inventory ([pscustomobject]@{
    repairOrders = @($Manifest.records.repairOrders)
    repairSteps = @($Manifest.records.repairSteps)
    repairCommands = @($Manifest.records.repairCommands)
    repairEscalations = @($Manifest.records.repairEscalations)
    roomApplications = @($Manifest.records.roomApplications)
    applicationSteps = @($Manifest.records.applicationSteps)
    reservations = @($Manifest.records.reservations)
    roomHolds = @($Manifest.records.roomHolds)
    repairBlocks = @($Manifest.records.repairBlocks)
    affectedApplications = @($Manifest.records.affectedApplications)
    holdAttempts = @($Manifest.records.holdAttempts)
    cancelledSources = @($Manifest.records.cancelledSources)
    notifications = @($Manifest.records.notifications)
    foreignReferences = @($Manifest.foreignReferences)
    finalizedAuditCount = [int]$Manifest.finalizedAuditCount
  })
  if (($Manifest.cleanupEligible -ne (@($normalizedInventory.ForeignReferences).Count -eq 0)) -or
      (@($Manifest.foreignReferences).Count -ne @($normalizedInventory.ForeignReferences).Count)) {
    throw "Invalid or untrusted business manifest."
  }
  foreach ($observation in @($Manifest.observations)) {
    $observationNames = @(Get-CampusObjectPropertyNames -Value $observation)
    if (($observationNames -join "`n") -cne (@("kind", "id", "reference", "label") -join "`n") -or
        @("repair", "roomApplication", "reservation") -cnotcontains [string]$observation.kind) {
      throw "Invalid or untrusted business manifest."
    }
    $parsed = [guid]::Empty
    if (-not [guid]::TryParse([string]$observation.id, [ref]$parsed) -or
        [string]$observation.reference -match "[\r\n]" -or
        [string]$observation.label -match "[\r\n]") {
      throw "Invalid or untrusted business manifest."
    }
  }
  Assert-CampusBusinessObservationsOwned -Observations @($Manifest.observations) `
    -Records $normalizedInventory.Records
  return $Manifest
}

function Read-CampusBusinessManifest {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path,
    [Parameter(Mandatory = $true)]
    $Plan,
    [string[]]$AllowedLifecycles = @("INVENTORIED", "FINALIZING")
  )
  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
    throw "Business manifest is missing."
  }
  try {
    $item = Get-Item -LiteralPath $Path -ErrorAction Stop
    if ($item.Length -le 0 -or $item.Length -gt 2097152) {
      throw "Invalid business manifest."
    }
    $manifest = Get-Content -Raw -Encoding utf8 -LiteralPath $Path | ConvertFrom-Json -ErrorAction Stop
    return Assert-CampusBusinessManifest -Manifest $manifest -Plan $Plan `
      -AllowedLifecycles $AllowedLifecycles
  } catch {
    throw "Invalid or untrusted business manifest."
  }
}

function Write-CampusBusinessManifest {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path,
    [Parameter(Mandatory = $true)]
    $Manifest,
    [Parameter(Mandatory = $true)]
    $Plan
  )
  [void](Assert-CampusBusinessManifest -Manifest $Manifest -Plan $Plan)
  Write-CampusAtomicJson -Path $Path -Value $Manifest
}

function Get-CampusBusinessRecordSignature {
  param(
    [Parameter(Mandatory = $true)]
    $Records
  )
  $signature = [ordered]@{}
  $signature.repairOrders = @($Records.repairOrders | ForEach-Object { "$($_.id)|$($_.reference)|$($_.status)" } | Sort-Object)
  $signature.repairSteps = @($Records.repairSteps | ForEach-Object { [string][long]$_ } | Sort-Object)
  $signature.repairCommands = @($Records.repairCommands | ForEach-Object { "$($_.orderId)|$($_.operation)|$($_.completed)" } | Sort-Object)
  $signature.repairEscalations = @($Records.repairEscalations | ForEach-Object { "$($_.orderId)|$($_.cycle)|$($_.notified)" } | Sort-Object)
  $signature.roomApplications = @($Records.roomApplications | ForEach-Object { "$($_.id)|$($_.reference)|$($_.status)" } | Sort-Object)
  $signature.applicationSteps = @($Records.applicationSteps | ForEach-Object { [string][long]$_ } | Sort-Object)
  $signature.reservations = @($Records.reservations | ForEach-Object { "$($_.id)|$($_.reference)|$($_.status)" } | Sort-Object)
  $signature.roomHolds = @($Records.roomHolds | ForEach-Object { "$($_.applicationId)|$($_.roomId)|$($_.released)" } | Sort-Object)
  $signature.repairBlocks = @($Records.repairBlocks | ForEach-Object { "$($_.ticketId)|$($_.roomId)|$($_.released)" } | Sort-Object)
  $signature.affectedApplications = @($Records.affectedApplications | ForEach-Object { "$($_.ticketId)|$($_.applicationId)" } | Sort-Object)
  $signature.holdAttempts = @($Records.holdAttempts | ForEach-Object { "$($_.attemptId)|$($_.applicationId)|$($_.roomId)" } | Sort-Object)
  $signature.cancelledSources = @($Records.cancelledSources | ForEach-Object { "$($_.kind)|$($_.sourceId)|$($_.roomId)" } | Sort-Object)
  $signature.notifications = @($Records.notifications | ForEach-Object { "$($_.id)|$($_.businessKey)|$($_.status)" } | Sort-Object)
  return $signature | ConvertTo-Json -Compress -Depth 5
}

function Test-CampusBusinessInventoryMatchesManifest {
  param(
    [Parameter(Mandatory = $true)]
    $Manifest,
    [Parameter(Mandatory = $true)]
    $Inventory
  )
  $normalized = ConvertTo-CampusBusinessInventoryRecords -Inventory $Inventory
  $manifestSignature = Get-CampusBusinessRecordSignature -Records $Manifest.records
  $inventorySignature = Get-CampusBusinessRecordSignature -Records $normalized.Records
  $foreignSignature = (@($Manifest.foreignReferences | ForEach-Object { "$($_.type)|$($_.id)|$($_.reason)" } | Sort-Object) -join "`n")
  $currentForeignSignature = (@($normalized.ForeignReferences | ForEach-Object { "$($_.type)|$($_.id)|$($_.reason)" } | Sort-Object) -join "`n")
  return $manifestSignature -ceq $inventorySignature -and
    $foreignSignature -ceq $currentForeignSignature
}
