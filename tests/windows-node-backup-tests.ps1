Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $repoRoot 'windows/Dotfiles.WindowsNodeBackup.psm1') -Force
$backupModule = Get-Module Dotfiles.WindowsNodeBackup
& $backupModule {
    $allowA = 'O:SYG:SYD:(A;ID;0x1200a9;;;BU)(A;ID;FA;;;BA)'
    $allowB = 'O:SYG:SYD:AI(A;ID;FA;;;BA)(A;ID;0x1200a9;;;BU)'
    if (-not (Test-DotfilesSnapshotSecurity -Expected $allowA -Actual $allowB)) { throw 'Equivalent allow ACEs should not depend on order.' }
    $denyA = 'O:SYG:SYD:(D;;0x2;;;BU)(A;;FA;;;BU)'
    $denyB = 'O:SYG:SYD:(A;;FA;;;BU)(D;;0x2;;;BU)'
    if (Test-DotfilesSnapshotSecurity -Expected $denyA -Actual $denyB) { throw 'Reordering deny ACEs must not be accepted.' }
}

$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('dotfiles-node-backup-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $testRoot | Out-Null
$resolvedRoot = (Resolve-Path -LiteralPath $testRoot).Path
$safePrefix = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\dotfiles-node-backup-test-'
if (-not $resolvedRoot.StartsWith($safePrefix, [StringComparison]::OrdinalIgnoreCase)) { throw 'Unexpected test directory.' }
try {
    $runtime = Join-Path $resolvedRoot 'old-node'
    $prefix = Join-Path $resolvedRoot 'custom globals'
    $backups = Join-Path $resolvedRoot 'backups'
    New-Item -ItemType Directory -Path $runtime, (Join-Path $prefix 'node_modules\local-only') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $runtime 'node.exe'), 'modified runtime fixture')
    [IO.File]::WriteAllText((Join-Path $prefix 'node_modules\local-only\index.js'), 'unpublished local module fixture')
    $manifestPath = Save-DotfilesNodeFileBackup -RuntimeDirectory $runtime -GlobalPrefix $prefix -DestinationRoot $backups
    $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    if ($manifest.Version -ne 1 -or @($manifest.Sources).Count -ne 2) { throw 'Backup manifest is incomplete.' }
    $snapshot = Split-Path -Parent $manifestPath
    if ((Get-Content -LiteralPath (Join-Path $snapshot 'runtime\node.exe') -Raw) -ne 'modified runtime fixture') { throw 'Runtime file was not preserved.' }
    if ((Get-Content -LiteralPath (Join-Path $snapshot 'globals\node_modules\local-only\index.js') -Raw) -ne 'unpublished local module fixture') { throw 'Global module was not preserved.' }

    $restoredRuntime = Join-Path $resolvedRoot 'restored-node'
    $restoredGlobals = Join-Path $resolvedRoot 'restored-globals'
    Restore-DotfilesNodeFileBackup -ManifestPath $manifestPath -RuntimeDestination $restoredRuntime -GlobalDestination $restoredGlobals
    if ((Get-Content -LiteralPath (Join-Path $restoredRuntime 'node.exe') -Raw) -ne 'modified runtime fixture') { throw 'Runtime recovery failed.' }
    if ((Get-Content -LiteralPath (Join-Path $restoredGlobals 'node_modules\local-only\index.js') -Raw) -ne 'unpublished local module fixture') { throw 'Global module recovery failed.' }
    $failed = $false
    try { Restore-DotfilesNodeFileBackup -ManifestPath $manifestPath -RuntimeDestination $restoredRuntime -GlobalDestination $restoredGlobals } catch { $failed = $true }
    if (-not $failed) { throw 'Recovery must not overwrite existing data.' }
    [IO.File]::WriteAllText((Join-Path $snapshot 'runtime\node.exe'), 'corrupted backup')
    $corruptTarget = Join-Path $resolvedRoot 'corrupt-recovery'
    $failed = $false
    try { Restore-DotfilesNodeFileBackup -ManifestPath $manifestPath -RuntimeDestination $corruptTarget -GlobalDestination (Join-Path $resolvedRoot 'corrupt-globals') } catch { $failed = $true }
    if (-not $failed -or (Test-Path -LiteralPath $corruptTarget)) { throw 'A corrupted backup must fail before recovery writes.' }

    $failed = $false
    try { Save-DotfilesNodeFileBackup -RuntimeDirectory $runtime -GlobalPrefix $prefix -DestinationRoot (Join-Path $runtime 'inside') } catch { $failed = $true }
    if (-not $failed) { throw 'A destination inside a source must be rejected.' }
    $streamFile = Join-Path $runtime 'node.exe'
    Set-Content -LiteralPath $streamFile -Stream 'fixture' -Value 'extra'
    $failed = $false
    try { Save-DotfilesNodeFileBackup -RuntimeDirectory $runtime -GlobalPrefix $prefix -DestinationRoot $backups } catch { $failed = $true }
    if (-not $failed) { throw 'Alternate streams must stop the backup.' }
    Remove-Item -LiteralPath $streamFile -Stream 'fixture'
    $junction = Join-Path $prefix 'junction-fixture'
    New-Item -ItemType Junction -Path $junction -Target $runtime -ErrorAction Stop | Out-Null
    $failed = $false
    try { Save-DotfilesNodeFileBackup -RuntimeDirectory $runtime -GlobalPrefix $prefix -DestinationRoot $backups } catch { $failed = $true }
    if (-not $failed) { throw 'A junction must stop the backup.' }
    [IO.Directory]::Delete($junction)
    if (-not (Test-Path -LiteralPath (Join-Path $runtime 'node.exe'))) { throw 'The junction target was unexpectedly changed.' }

    $fakeNpm = Join-Path $resolvedRoot 'npm.cmd'
    Set-Content -LiteralPath $fakeNpm -Value "@echo $prefix"
    $inventoryFile = Join-Path $resolvedRoot 'inventory.json'
    @{ NpmExecutable = $fakeNpm; NodeExecutable = (Join-Path $runtime 'node.exe') } | ConvertTo-Json | Set-Content -LiteralPath $inventoryFile
    Import-Module (Join-Path $repoRoot 'windows/Dotfiles.WindowsNode.psm1') -Force
    $nodeModule = Get-Module Dotfiles.WindowsNode
    $defaultSupported = & $nodeModule { param($appData) Test-DotfilesNvmCommunityGlobalPrefix -Prefix (Join-Path $appData 'npm') -AppData $appData } $resolvedRoot
    $customSupported = & $nodeModule { param($custom, $appData) Test-DotfilesNvmCommunityGlobalPrefix -Prefix $custom -AppData $appData } $prefix $resolvedRoot
    if (-not $defaultSupported -or $customSupported) { throw 'NVM Community prefix detection is incorrect.' }
    & $nodeModule {
        param($fixtureInventory, $fixtureRuntime)
        $script:fixtureInventory = $fixtureInventory
        $script:fixtureRuntime = $fixtureRuntime
        $script:attemptedInstall = 0
        $script:backupAttempted = 0
        function script:Get-DotfilesNodeState { [pscustomobject]@{ HasLegacyNvm = $false; OtherNodePaths = @(); HasStandaloneNode = $true; StandaloneIds = @('OpenJS.NodeJS.LTS'); StandalonePaths = @($script:fixtureRuntime); NvmExecutable = $null } }
        function script:Save-DotfilesNodeInventory { param($State) $script:fixtureInventory }
        function script:Test-DotfilesNvmCommunityGlobalPrefix { param($Prefix, $AppData) $true }
        function script:Save-DotfilesNodeFileBackup { param($RuntimeDirectory, $GlobalPrefix, $DestinationRoot) $script:backupAttempted++; throw 'Simulated backup failure' }
        function script:winget { $script:attemptedInstall++ }
    } $inventoryFile (Join-Path $runtime 'node.exe')
    $failed = $false
    try { Invoke-DotfilesNvmBootstrap -ExplicitMigration } catch { $failed = $true }
    $attemptedInstall = & $nodeModule { $script:attemptedInstall }
    $backupAttempted = & $nodeModule { $script:backupAttempted }
    if (-not $failed -or $attemptedInstall -ne 0 -or $backupAttempted -ne 1) { throw 'A backup failure must stop before NVM installation.' }
    Write-Host 'Node backup fixture tests passed.'
} finally {
    if ((Test-Path -LiteralPath $resolvedRoot) -and (Resolve-Path -LiteralPath $resolvedRoot).Path.StartsWith($safePrefix, [StringComparison]::OrdinalIgnoreCase)) { Remove-Item -LiteralPath $resolvedRoot -Recurse -Force }
}
