# File snapshot helpers for standalone Node migration. Importing has no side effects.
Set-StrictMode -Version Latest

function Test-DotfilesSnapshotSecurity {
    param([Parameter(Mandatory = $true)][string]$Expected, [Parameter(Mandatory = $true)][string]$Actual)
    # Windows may set the auto-inherited bookkeeping flag when applying an
    # otherwise identical descriptor. Keep protection flags and every ACE.
    $ignored = [Security.AccessControl.ControlFlags]::DiscretionaryAclAutoInherited -bor [Security.AccessControl.ControlFlags]::SystemAclAutoInherited
    $left = New-Object Security.AccessControl.RawSecurityDescriptor($Expected)
    $right = New-Object Security.AccessControl.RawSecurityDescriptor($Actual)
    $left.SetFlags($left.ControlFlags -band (-bnot $ignored))
    $right.SetFlags($right.ControlFlags -band (-bnot $ignored))
    if ($left.GetSddlForm([Security.AccessControl.AccessControlSections]::All) -eq $right.GetSddlForm([Security.AccessControl.AccessControlSections]::All)) { return $true }
    if ($left.ControlFlags -ne $right.ControlFlags -or [string]$left.Owner -ne [string]$right.Owner -or [string]$left.Group -ne [string]$right.Group -or $left.SystemAcl -or $right.SystemAcl -or -not $left.DiscretionaryAcl -or -not $right.DiscretionaryAcl -or $left.DiscretionaryAcl.Revision -ne $right.DiscretionaryAcl.Revision) { return $false }
    # Windows can reorder allow-only ACEs when applying inheritance. Deny or
    # callback ACE ordering can change access, so those still require exact SDDL.
    $aceLists = @()
    foreach ($acl in @($left.DiscretionaryAcl, $right.DiscretionaryAcl)) {
        $aces = @()
        foreach ($ace in $acl) {
            if ($ace -isnot [Security.AccessControl.CommonAce] -or $ace.AceQualifier -ne [Security.AccessControl.AceQualifier]::AccessAllowed -or $ace.IsCallback) { return $false }
            $bytes = New-Object byte[] $ace.BinaryLength
            $ace.GetBinaryForm($bytes, 0)
            $aces += [Convert]::ToBase64String($bytes)
        }
        $aceLists += ,@($aces | Sort-Object -CaseSensitive)
    }
    if ($aceLists[0].Count -ne $aceLists[1].Count) { return $false }
    return @((Compare-Object $aceLists[0] $aceLists[1] -CaseSensitive)).Count -eq 0
}

function Set-DotfilesSnapshotDirectoryTimes {
    param([Parameter(Mandatory = $true)][string]$Root, [Parameter(Mandatory = $true)][object[]]$Entries)
    # Copying children can change directory timestamps after robocopy creates
    # them. Restore times from the leaves upwards before verification.
    $paths = @((Get-Item -LiteralPath $Root -Force -ErrorAction Stop)) + @(Get-ChildItem -LiteralPath $Root -Recurse -Force -ErrorAction Stop)
    if (@($paths | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint }).Count) { throw "A reparse point appeared in the copied tree: $Root" }
    foreach ($entry in @($Entries | Where-Object { $_.Directory } | Sort-Object { $_.RelativePath.Length } -Descending)) {
        $path = if ($entry.RelativePath) { Join-Path $Root $entry.RelativePath } else { $Root }
        [IO.Directory]::SetLastWriteTimeUtc($path, [DateTime]::new([long]$entry.LastWriteUtc, [DateTimeKind]::Utc))
    }
}

function Get-DotfilesSnapshotEntries {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rootPath = [IO.Path]::GetFullPath($Root).TrimEnd('\')
    $rootItem = Get-Item -LiteralPath $rootPath -Force -ErrorAction Stop
    if (-not $rootItem.PSIsContainer) { throw "Snapshot source is not a directory: $rootPath" }

    # Reject redirected ancestors as well as links within a tree. Following a link
    # could silently omit or overwrite data outside the selected source.
    $ancestor = $rootItem
    while ($ancestor) {
        if ($ancestor.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Snapshot source uses a reparse point: $($ancestor.FullName)" }
        $parent = [IO.Directory]::GetParent($ancestor.FullName)
        $ancestor = if ($parent) { Get-Item -LiteralPath $parent.FullName -Force -ErrorAction Stop } else { $null }
    }

    $items = @($rootItem) + @(Get-ChildItem -LiteralPath $rootPath -Recurse -Force -ErrorAction Stop)
    foreach ($item in $items) {
        $item.Refresh()
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Snapshot source contains a reparse point: $($item.FullName)" }
        if ($item.Attributes -band ([IO.FileAttributes]::Encrypted -bor [IO.FileAttributes]::Offline)) { throw "Snapshot source contains encrypted or offline data: $($item.FullName)" }
        $streams = @(Get-Item -LiteralPath $item.FullName -Stream * -ErrorAction Stop | Where-Object { $_.Stream -ne ':$DATA' })
        if ($streams.Count) { throw "Snapshot source contains alternate data streams: $($item.FullName)" }
        $relative = if ($item.FullName.Equals($rootPath, [StringComparison]::OrdinalIgnoreCase)) { '' } else { $item.FullName.Substring($rootPath.Length + 1) }
        [pscustomobject]@{
            RelativePath = $relative
            Directory = [bool]$item.PSIsContainer
            Length = if ($item.PSIsContainer) { 0 } else { [long]$item.Length }
            Hash = if ($item.PSIsContainer) { $null } else { (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256 -ErrorAction Stop).Hash }
            Attributes = [int]$item.Attributes
            LastWriteUtc = $item.LastWriteTimeUtc.Ticks
            Security = (Get-Acl -LiteralPath $item.FullName -ErrorAction Stop).Sddl
        }
    }
}

function Save-DotfilesNodeFileBackup {
    param(
        [Parameter(Mandatory = $true)][string]$RuntimeDirectory,
        [Parameter(Mandatory = $true)][string]$GlobalPrefix,
        [Parameter(Mandatory = $true)][string]$DestinationRoot
    )

    foreach ($path in @($RuntimeDirectory, $GlobalPrefix, $DestinationRoot)) {
        if ($path -notmatch '^[A-Za-z]:[\\/]') { throw 'Snapshot paths must be absolute local paths.' }
    }
    $sources = @(
        [pscustomobject]@{ Name = 'runtime'; Path = [IO.Path]::GetFullPath($RuntimeDirectory).TrimEnd('\') },
        [pscustomobject]@{ Name = 'globals'; Path = [IO.Path]::GetFullPath($GlobalPrefix).TrimEnd('\') }
    )
    $destinationRootPath = [IO.Path]::GetFullPath($DestinationRoot).TrimEnd('\')
    foreach ($source in $sources) {
        if (-not [IO.Path]::IsPathRooted($source.Path) -or $source.Path.StartsWith('\\')) { throw 'Snapshot sources must be absolute local paths.' }
        if ($source.Path.Equals([IO.Path]::GetPathRoot($source.Path).TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase)) { throw 'A drive root cannot be snapshotted.' }
        if ($destinationRootPath.Equals($source.Path, [StringComparison]::OrdinalIgnoreCase) -or $destinationRootPath.StartsWith($source.Path + '\', [StringComparison]::OrdinalIgnoreCase)) { throw 'The backup destination cannot be inside a source directory.' }
    }

    $snapshots = @()
    foreach ($source in $sources) {
        $exists = Test-Path -LiteralPath $source.Path -PathType Container
        if (-not $exists -and (Test-Path -LiteralPath $source.Path)) { throw "Snapshot source is not a directory: $($source.Path)" }
        if ($source.Name -eq 'runtime' -and -not $exists) { throw 'Standalone Node directory is missing.' }
        $entries = if ($exists) { @(Get-DotfilesSnapshotEntries -Root $source.Path) } else { @() }
        $snapshots += [pscustomobject]@{ Name = $source.Name; OriginalPath = $source.Path; Exists = $exists; Entries = $entries }
    }

    New-Item -ItemType Directory -Path $destinationRootPath -Force -ErrorAction Stop | Out-Null
    $required = [long](($snapshots | ForEach-Object { $_.Entries } | Measure-Object -Property Length -Sum).Sum)
    $driveRoot = [IO.Path]::GetPathRoot($destinationRootPath)
    $drive = New-Object IO.DriveInfo($driveRoot)
    if ($drive.AvailableFreeSpace -lt ($required + 8MB)) { throw 'Insufficient space for the Node file backup.' }
    $snapshotPath = Join-Path $destinationRootPath ('node-files-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $snapshotPath -ErrorAction Stop | Out-Null

    foreach ($snapshot in $snapshots) {
        if (-not $snapshot.Exists) { continue }
        $target = Join-Path $snapshotPath $snapshot.Name
        & robocopy.exe $snapshot.OriginalPath $target /E /COPY:DAT /DCOPY:DAT /XJ /SL /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
        if ($LASTEXITCODE -gt 1) { throw "Node file backup failed; incomplete files are in $snapshotPath (robocopy $LASTEXITCODE)." }
        Set-DotfilesSnapshotDirectoryTimes -Root $target -Entries $snapshot.Entries
        $copied = @(Get-DotfilesSnapshotEntries -Root $target)
        if ($copied.Count -ne $snapshot.Entries.Count) { throw "Node file backup verification failed; inspect $snapshotPath." }
        $byPath = @{}
        foreach ($entry in $copied) { $byPath[$entry.RelativePath] = $entry }
        foreach ($entry in $snapshot.Entries) {
            $copy = $byPath[$entry.RelativePath]
            if (-not $copy -or $copy.Directory -ne $entry.Directory -or $copy.Length -ne $entry.Length -or $copy.Hash -ne $entry.Hash) { throw "Node file backup content verification failed for '$($entry.RelativePath)' in $($snapshot.Name); inspect $snapshotPath." }
            if ($copy.Attributes -ne $entry.Attributes) { throw "Node file backup attribute verification failed for '$($entry.RelativePath)' in $($snapshot.Name); inspect $snapshotPath." }
            if ([math]::Abs($copy.LastWriteUtc - $entry.LastWriteUtc) -gt [TimeSpan]::TicksPerSecond) { throw "Node file backup timestamp verification failed for '$($entry.RelativePath)' in $($snapshot.Name); inspect $snapshotPath." }
        }
        # A second source scan catches changes made while the copy was in progress.
        $after = @(Get-DotfilesSnapshotEntries -Root $snapshot.OriginalPath)
        if ($after.Count -ne $snapshot.Entries.Count) { throw "Node files changed during backup; inspect $snapshotPath and retry." }
        $afterByPath = @{}
        foreach ($entry in $after) { $afterByPath[$entry.RelativePath] = $entry }
        foreach ($entry in $snapshot.Entries) {
            $current = $afterByPath[$entry.RelativePath]
            if (-not $current -or $current.Directory -ne $entry.Directory -or $current.Length -ne $entry.Length -or $current.Hash -ne $entry.Hash) { throw "Node file content changed during backup at '$($entry.RelativePath)' in $($snapshot.Name); inspect $snapshotPath and retry." }
            if ($current.Attributes -ne $entry.Attributes) { throw "Node file attributes changed during backup at '$($entry.RelativePath)' in $($snapshot.Name); inspect $snapshotPath and retry." }
            if ([math]::Abs($current.LastWriteUtc - $entry.LastWriteUtc) -gt [TimeSpan]::TicksPerSecond) {
                # Windows can flush a directory's last-write time late. Every
                # descendant and file hash was checked, so record the latest time.
                if ($entry.Directory) { $entry.LastWriteUtc = $current.LastWriteUtc }
                else { throw "Node file timestamp changed during backup at '$($entry.RelativePath)' in $($snapshot.Name); inspect $snapshotPath and retry." }
            }
            if ($current.Security -ne $entry.Security) { throw "Node file security changed during backup at '$($entry.RelativePath)' in $($snapshot.Name); inspect $snapshotPath and retry." }
        }
        Set-DotfilesSnapshotDirectoryTimes -Root $target -Entries $snapshot.Entries
    }
    $manifestPath = Join-Path $snapshotPath 'manifest.json'
    [ordered]@{ Version = 1; CreatedAt = (Get-Date).ToString('o'); Sources = $snapshots } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $manifestPath -Encoding UTF8 -ErrorAction Stop
    $savedManifest = Get-Content -LiteralPath $manifestPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ($savedManifest.Version -ne 1 -or @($savedManifest.Sources).Count -ne 2) { throw "Node backup manifest could not be verified; inspect $snapshotPath." }
    return $manifestPath
}

function Restore-DotfilesNodeFileBackup {
    param(
        [Parameter(Mandatory = $true)][string]$ManifestPath,
        [Parameter(Mandatory = $true)][string]$RuntimeDestination,
        [Parameter(Mandatory = $true)][string]$GlobalDestination
    )

    $manifestFile = Get-Item -LiteralPath $ManifestPath -ErrorAction Stop
    $manifest = Get-Content -LiteralPath $manifestFile.FullName -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ($manifest.Version -ne 1 -or @($manifest.Sources).Count -ne 2) { throw 'Unsupported Node backup manifest.' }
    $targets = @{ runtime = $RuntimeDestination; globals = $GlobalDestination }
    $plans = @()
    foreach ($name in @('runtime', 'globals')) {
        $snapshot = @($manifest.Sources | Where-Object { $_.Name -eq $name })
        if ($snapshot.Count -ne 1) { throw 'Invalid Node backup source list.' }
        $rawTarget = $targets[$name]
        if ($rawTarget -notmatch '^[A-Za-z]:[\\/]') { throw 'Restore destinations must be absolute local paths.' }
        $target = [IO.Path]::GetFullPath($rawTarget).TrimEnd('\')
        if ($target.Equals([IO.Path]::GetPathRoot($target).TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase)) { throw 'A drive root cannot be a restore destination.' }
        if (Test-Path -LiteralPath $target) { throw "Restore destination already exists: $target" }
        $backupRoot = $manifestFile.DirectoryName.TrimEnd('\')
        if ($target.Equals($backupRoot, [StringComparison]::OrdinalIgnoreCase) -or $target.StartsWith($backupRoot + '\', [StringComparison]::OrdinalIgnoreCase)) { throw 'Restore destinations cannot be inside the backup.' }
        $parentPath = [IO.Path]::GetDirectoryName($target)
        while ($parentPath) {
            if (Test-Path -LiteralPath $parentPath) {
                $parent = Get-Item -LiteralPath $parentPath -Force -ErrorAction Stop
                if ($parent.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Restore destination uses a reparse point: $parentPath" }
            }
            $parentPath = [IO.Path]::GetDirectoryName($parentPath)
        }
        $source = Join-Path $manifestFile.DirectoryName $name
        if ($snapshot[0].Exists) {
            $actual = @(Get-DotfilesSnapshotEntries -Root $source)
            $expected = @($snapshot[0].Entries)
            if ($actual.Count -ne $expected.Count) { throw "Backup verification failed for $name." }
            $byPath = @{}
            foreach ($entry in $actual) { $byPath[$entry.RelativePath] = $entry }
            $seen = @{}
            foreach ($entry in $expected) {
                $relative = [string]$entry.RelativePath
                if ([IO.Path]::IsPathRooted($relative) -or $relative.Contains(':') -or @($relative -split '[\\/]' | Where-Object { $_ -in @('.', '..') }).Count) { throw 'Unsafe path in Node backup manifest.' }
                if ($seen.ContainsKey($relative)) { throw 'Duplicate path in Node backup manifest.' }
                $seen[$relative] = $true
                $security = if ($entry.Directory) { New-Object Security.AccessControl.DirectorySecurity } else { New-Object Security.AccessControl.FileSecurity }
                $security.SetSecurityDescriptorSddlForm([string]$entry.Security)
                $item = $byPath[$relative]
                if (-not $item -or $item.Directory -ne $entry.Directory -or $item.Length -ne $entry.Length -or $item.Hash -ne $entry.Hash -or $item.Attributes -ne $entry.Attributes -or [math]::Abs($item.LastWriteUtc - $entry.LastWriteUtc) -gt [TimeSpan]::TicksPerSecond) { throw "Backup verification failed for $name." }
            }
        }
        $plans += [pscustomobject]@{ Source = $source; Target = $target; Snapshot = $snapshot[0] }
    }
    if ($plans[0].Target.Equals($plans[1].Target, [StringComparison]::OrdinalIgnoreCase) -or $plans[0].Target.StartsWith($plans[1].Target + '\', [StringComparison]::OrdinalIgnoreCase) -or $plans[1].Target.StartsWith($plans[0].Target + '\', [StringComparison]::OrdinalIgnoreCase)) { throw 'Restore destinations must not overlap.' }

    foreach ($plan in $plans) {
        if (-not $plan.Snapshot.Exists) { continue }
        & robocopy.exe $plan.Source $plan.Target /E /COPY:DAT /DCOPY:DAT /XJ /SL /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
        if ($LASTEXITCODE -gt 1) { throw "Restore failed; inspect $($plan.Target) (robocopy $LASTEXITCODE)." }
        Set-DotfilesSnapshotDirectoryTimes -Root $plan.Target -Entries $plan.Snapshot.Entries
        $restored = @(Get-DotfilesSnapshotEntries -Root $plan.Target)
        if ($restored.Count -ne @($plan.Snapshot.Entries).Count) { throw "Restore verification failed for $($plan.Target)." }
        $restoredByPath = @{}
        foreach ($item in $restored) { $restoredByPath[$item.RelativePath] = $item }
        foreach ($entry in $plan.Snapshot.Entries) {
            $item = $restoredByPath[$entry.RelativePath]
            if (-not $item -or $item.Directory -ne $entry.Directory -or $item.Length -ne $entry.Length -or $item.Hash -ne $entry.Hash -or $item.Attributes -ne $entry.Attributes -or [math]::Abs($item.LastWriteUtc - $entry.LastWriteUtc) -gt [TimeSpan]::TicksPerSecond) { throw "Restore verification failed for $($plan.Target)." }
        }
        # Restore directory ACLs before their children so inherited entries are
        # calculated against the original parent security, then verify each ACL.
        foreach ($entry in @($plan.Snapshot.Entries | Sort-Object { $_.RelativePath.Length })) {
            $path = if ($entry.RelativePath) { Join-Path $plan.Target $entry.RelativePath } else { $plan.Target }
            $security = if ($entry.Directory) { New-Object Security.AccessControl.DirectorySecurity } else { New-Object Security.AccessControl.FileSecurity }
            $security.SetSecurityDescriptorSddlForm([string]$entry.Security)
            Set-Acl -LiteralPath $path -AclObject $security -ErrorAction Stop
            if (-not (Test-DotfilesSnapshotSecurity -Expected $entry.Security -Actual (Get-Acl -LiteralPath $path -ErrorAction Stop).Sddl)) { throw "Restore security verification failed for $path." }
        }
    }
}

Export-ModuleMember -Function Save-DotfilesNodeFileBackup, Restore-DotfilesNodeFileBackup
