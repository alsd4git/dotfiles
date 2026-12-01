[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:DOTFILES_DISPOSABLE_WINDOWS -ne '1' -or -not $env:RUNNER_TEMP) {
    throw 'This integration test requires a disposable GitHub-hosted Windows runner.'
}

$winget = (Get-Command winget.exe -ErrorAction Stop).Source
$nodeDirectory = Join-Path $env:ProgramFiles 'nodejs'
$env:PATH = @((Join-Path $env:WINDIR 'System32'), $env:WINDIR, (Split-Path -Parent $winget), $nodeDirectory) -join ';'

& $winget install --id OpenJS.NodeJS.LTS --exact --source winget --version 26.13.1 --silent --accept-package-agreements --accept-source-agreements
if ($LASTEXITCODE -ne 0) { throw "Standalone Node installation failed: $LASTEXITCODE" }
$standaloneNode = Join-Path $nodeDirectory 'node.exe'
$standaloneNpm = Join-Path $nodeDirectory 'npm.cmd'
if (-not (Test-Path -LiteralPath $standaloneNode) -or -not (Test-Path -LiteralPath $standaloneNpm)) { throw 'Standalone Node or npm was not installed in the expected path.' }
$version = @(& $standaloneNode --version)
if ($LASTEXITCODE -ne 0 -or $version.Count -ne 1 -or $version[0] -ne 'v26.13.1') { throw 'Unexpected standalone Node version.' }
$env:npm_config_prefix = Join-Path $env:APPDATA 'npm'
& $standaloneNpm install --global is-number@7.0.0
if ($LASTEXITCODE -ne 0) { throw 'Failed to install the global package fixture.' }
$originalPrefix = @(& $standaloneNpm config get prefix)
if ($LASTEXITCODE -ne 0 -or $originalPrefix.Count -ne 1) { throw 'Could not find the standalone global prefix.' }
$fixtureData = Join-Path $originalPrefix[0] 'node_modules\is-number\dotfiles-local-fixture.txt'
[IO.File]::WriteAllText($fixtureData, 'local data not available from the npm registry')

$repoRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $repoRoot 'windows/Dotfiles.WindowsPackages.psm1') -Force
Import-Module (Join-Path $repoRoot 'windows/Dotfiles.WindowsNode.psm1') -Force
$state = Get-DotfilesNodeState
if ((Get-DotfilesNodePlan -State $state) -ne 'Prompt') { throw 'Standalone Node was not detected as a migration requiring consent.' }
Invoke-DotfilesNvmBootstrap -DryRun -ExplicitMigration
Invoke-DotfilesNvmBootstrap -NonInteractive
if (-not (Test-Path -LiteralPath $standaloneNode) -or (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'Author Software\nvm\nvm.exe'))) { throw 'Dry-run or noninteractive mode changed the installation.' }

$previousPrefix = $env:npm_config_prefix
try {
    $env:npm_config_prefix = Join-Path $env:RUNNER_TEMP 'custom-global-prefix'
    New-Item -ItemType Directory -Force -Path (Join-Path $env:npm_config_prefix 'node_modules') | Out-Null
    $inventoryDirectory = Join-Path $env:LOCALAPPDATA 'dotfiles\node-migration'
    $beforeCount = if (Test-Path -LiteralPath $inventoryDirectory) { @(Get-ChildItem -LiteralPath $inventoryDirectory -Filter 'before-nvm-*.json').Count } else { 0 }
    $failed = $false
    try { Invoke-DotfilesNvmBootstrap -ExplicitMigration } catch { $failed = $true }
    if (-not $failed -or -not (Test-Path -LiteralPath $standaloneNode) -or (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'Author Software\nvm\nvm.exe'))) { throw 'A custom global prefix must stop before NVM installation.' }
    if (@(Get-ChildItem -LiteralPath $inventoryDirectory -Filter 'before-nvm-*.json').Count -ne ($beforeCount + 1)) { throw 'The custom-prefix test did not reach the prefix guard.' }
} finally {
    $env:npm_config_prefix = $previousPrefix
}

$module = Get-Module Dotfiles.WindowsNode
& $module {
    $script:injectedInventoryFailureCount = 0
    function script:Save-DotfilesNodeInventory { param($State) $script:injectedInventoryFailureCount++; throw 'Simulated inventory failure.' }
}
$failed = $false
try { Invoke-DotfilesNvmBootstrap -ExplicitMigration } catch { $failed = $true }
$injected = & $module { $script:injectedInventoryFailureCount }
Import-Module (Join-Path $repoRoot 'windows/Dotfiles.WindowsNode.psm1') -Force
if (-not $failed -or $injected -ne 1 -or -not (Test-Path -LiteralPath $standaloneNode) -or (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'Author Software\nvm\nvm.exe'))) {
    throw 'Inventory failure did not stop before NVM installation.'
}

$module = Get-Module Dotfiles.WindowsNode
& $module {
    $script:injectedVerificationFailureCount = 0
    function script:Assert-DotfilesNpmInventory { param($Saved, $Adopted) $script:injectedVerificationFailureCount++; throw 'Simulated adopted inventory verification failure.' }
}
$failed = $false
try { Invoke-DotfilesNvmBootstrap -ExplicitMigration } catch { $failed = $true }
$injected = & $module { $script:injectedVerificationFailureCount }
if (-not $failed -or $injected -ne 1) { throw 'Expected the post-adoption verification failure.' }
$initialInventories = @(Get-ChildItem -LiteralPath (Join-Path $env:LOCALAPPDATA 'dotfiles\node-migration') -Filter 'before-nvm-*.json' | Where-Object { @((Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json).GlobalPackages) -contains 'is-number@7.0.0' })
if ($initialInventories.Count -ne 1) { throw 'Recovery inventory was not saved before the failure.' }
$initialInventory = Get-Content -LiteralPath $initialInventories[0].FullName -Raw | ConvertFrom-Json
if ($initialInventory.NodeVersion -ne '26.13.1' -or @($initialInventory.GlobalPackages) -notcontains 'is-number@7.0.0') { throw 'Recovery inventory is incomplete.' }
$fileManifests = @(Get-ChildItem -LiteralPath (Join-Path $env:LOCALAPPDATA 'dotfiles\node-migration') -Filter 'manifest.json' -Recurse)
if ($fileManifests.Count -ne 1) { throw 'Expected one verified Node file backup before the injected failure.' }
$recoveryId = [guid]::NewGuid().ToString('N')
$recoveredRuntime = Join-Path (Split-Path -Parent $nodeDirectory) ('node-backup-restore-' + $recoveryId)
$recoveredGlobals = Join-Path (Split-Path -Parent $originalPrefix[0]) ('npm-backup-restore-' + $recoveryId)
Import-Module (Join-Path $repoRoot 'windows/Dotfiles.WindowsNodeBackup.psm1') -Force
try {
    Restore-DotfilesNodeFileBackup -ManifestPath $fileManifests[0].FullName -RuntimeDestination $recoveredRuntime -GlobalDestination $recoveredGlobals
} catch {
    # These descriptors belong only to the disposable runner fixture.
    $snapshotManifest = Get-Content -LiteralPath $fileManifests[0].FullName -Raw | ConvertFrom-Json
    $entry = @($snapshotManifest.Sources | Where-Object Name -eq 'runtime')[0].Entries | Where-Object RelativePath -eq 'npx'
    $restoredNpx = Join-Path $recoveredRuntime 'npx'
    if ($entry -and (Test-Path -LiteralPath $restoredNpx)) {
        Write-Host "Fixture expected ACL: $($entry.Security -replace 'S-1-5-[0-9-]+', '<sid>')"
        Write-Host "Fixture restored ACL: $((Get-Acl -LiteralPath $restoredNpx).Sddl -replace 'S-1-5-[0-9-]+', '<sid>')"
    }
    throw
}
if ((& (Join-Path $recoveredRuntime 'node.exe') --version) -ne 'v26.13.1') { throw 'Recovered Node runtime did not run.' }
if ((Get-Content -LiteralPath (Join-Path $recoveredGlobals 'node_modules\is-number\dotfiles-local-fixture.txt') -Raw) -ne 'local data not available from the npm registry') { throw 'Recovered local module data differs from the original.' }
Import-Module (Join-Path $repoRoot 'windows/Dotfiles.WindowsPackages.psm1') -Force
Import-Module (Join-Path $repoRoot 'windows/Dotfiles.WindowsNode.psm1') -Force

# If the upstream installer left standalone Node in place, exercise a failed
# explicit uninstall before retrying. Some upstream versions may remove it earlier.
$stateAfterFailure = Get-DotfilesNodeState
if ((Get-DotfilesNodePlan -State $stateAfterFailure -ExplicitMigration) -eq 'Migrate' -and (Test-Path -LiteralPath $standaloneNode)) {
    $module = Get-Module Dotfiles.WindowsNode
    & $module {
        $script:injectedUninstallFailureCount = 0
        function script:winget {
            if ($args[0] -ne 'uninstall') { throw 'Unexpected winget command during uninstall failure test.' }
            $script:injectedUninstallFailureCount++
            $global:LASTEXITCODE = 1
        }
    }
    $failed = $false
    try { Invoke-DotfilesNvmBootstrap -ExplicitMigration } catch { $failed = $true }
    $injected = & $module { $script:injectedUninstallFailureCount }
    if (-not $failed -or $injected -ne 1 -or -not (Test-Path -LiteralPath $standaloneNode) -or -not (Test-Path -LiteralPath $initialInventories[0].FullName)) {
        throw 'Uninstall failure did not preserve standalone Node and the original inventory.'
    }
    Import-Module (Join-Path $repoRoot 'windows/Dotfiles.WindowsPackages.psm1') -Force
    Import-Module (Join-Path $repoRoot 'windows/Dotfiles.WindowsNode.psm1') -Force
} else {
    Write-Host 'Standalone Node was already removed by upstream adoption; the explicit uninstall failure fixture is not applicable.'
}

# Retry from the actual state left by the installer. Community adoption may
# already have removed standalone Node before our verification failed.
Invoke-DotfilesNvmBootstrap -ExplicitMigration
$nvm = Join-Path $env:LOCALAPPDATA 'Author Software\nvm\nvm.exe'
if (-not (Test-Path -LiteralPath $nvm)) { throw 'NVM was not installed.' }
$module = Get-Module Dotfiles.WindowsNode
$valid = & $module { param($exe) Test-DotfilesNvmDefault -NvmExecutable $exe } $nvm
if (-not $valid) { throw 'The adopted NVM default is not usable.' }
$root = & $module { param($exe) Get-DotfilesNvmInstallRoot -NvmExecutable $exe } $nvm
$adoptedNode = Join-Path $root 'v26.13.1\node.exe'
$adoptedNpm = Join-Path $root 'v26.13.1\node_modules\npm\bin\npm-cli.js'
$inventory = (& $adoptedNode $adoptedNpm ls -g --prefix (Split-Path -Parent $adoptedNode) --depth=0 --json | Out-String) | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $inventory.dependencies.'is-number'.version -ne '7.0.0') { throw 'The global package fixture was not preserved.' }
if (-not (Test-Path -LiteralPath $initialInventories[0].FullName)) { throw 'The original recovery inventory was not preserved.' }
if (Test-Path -LiteralPath $standaloneNode) { throw 'Standalone Node still exists at the former installation path.' }

# Reconstruct the persisted Windows environment and verify a genuinely new shell.
$machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
Write-Host "Relevant machine PATH entries: $(($machinePath -split ';' | Where-Object { $_ -match 'node|nvm|WindowsApps' }) -join ';')"
Write-Host "Relevant user PATH entries: $(($userPath -split ';' | Where-Object { $_ -match 'node|nvm|WindowsApps' }) -join ';')"
Get-ChildItem -LiteralPath (Split-Path -Parent $nvm) -Force | Select-Object Name, Attributes | Format-Table | Out-Host
foreach ($directory in @('.shim', '.nodejs')) {
    $path = Join-Path (Split-Path -Parent $nvm) $directory
    if (Test-Path -LiteralPath $path) { Get-ChildItem -LiteralPath $path -Force | Select-Object Name, Attributes | Format-Table | Out-Host }
}
$env:PATH = @($machinePath, $userPath) -join ';'
$newShell = @'
$ErrorActionPreference = 'Stop'
$paths = @(where.exe node)
if ($LASTEXITCODE -ne 0 -or $paths.Count -lt 1) { throw 'Node is absent from the persisted PATH.' }
if ($paths[0] -notmatch '[\\/]Author Software[\\/]nvm[\\/]') { throw "A non-NVM Node is first on the persisted PATH: $($paths[0])" }
if ((node --version) -ne 'v26.13.1' -or $LASTEXITCODE -ne 0) { throw 'Node did not resolve to the adopted version.' }
& npm --version
if ($LASTEXITCODE -ne 0) { throw 'npm failed in the new shell.' }
& npx --version
if ($LASTEXITCODE -ne 0) { throw 'npx failed in the new shell.' }
'@
$encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($newShell))
& (Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe') -NoLogo -NoProfile -NonInteractive -EncodedCommand $encoded
if ($LASTEXITCODE -ne 0) { throw 'Persisted PATH or Node tools failed in a new shell.' }
Write-Host 'Windows standalone Node to NVM migration and global package verification passed.'
