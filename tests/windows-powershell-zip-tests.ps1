[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'windows/Install-PowerShellZip.ps1')
Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'windows/Dotfiles.WindowsPowerShellZip.psm1') -Force

$root = Join-Path ([IO.Path]::GetTempPath()) ('dotfiles-pwsh-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root | Out-Null
$root = (Resolve-Path -LiteralPath $root).Path
$tempPrefix = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\dotfiles-pwsh-test-'
if (-not $root.StartsWith($tempPrefix, [StringComparison]::OrdinalIgnoreCase)) { throw 'Unexpected test directory.' }
function Invoke-RestMethod {
    param($Uri, $Headers, $ErrorAction)
    $arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
    $suffix = switch -Regex ($arch) { '^AMD64$' { 'x64'; break } '^ARM64$' { 'arm64'; break } '^x86$' { 'x86'; break } default { throw 'Unsupported test architecture.' } }
    $name = "PowerShell-7.7.0-win-$suffix.zip"
    [pscustomobject]@{ prerelease = $false; tag_name = 'v7.7.0'; assets = @([pscustomobject]@{ name = $name; digest = 'sha256:' + ('a' * 64); browser_download_url = "https://github.com/PowerShell/PowerShell/releases/download/v7.7.0/$name" }) }
}
function Invoke-WebRequest { param($Uri, $OutFile, [switch]$UseBasicParsing) Set-Content -LiteralPath $OutFile -Value 'invalid archive' }
try {
    $previousLocalAppData = $env:LOCALAPPDATA
    try {
        $env:LOCALAPPDATA = $root
        if (Test-DotfilesPowerShellZipPresent) { throw 'An empty destination must not be reported as installed.' }
        $fixture = Join-Path $root 'Programs\PowerShell\7'
        New-Item -ItemType Directory -Path $fixture -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $fixture 'pwsh.exe') -Value 'fixture'
        if (Test-DotfilesPowerShellZipPresent) { throw 'An unmanaged executable must not be reported as installed.' }
        Set-Content -LiteralPath (Join-Path $fixture '.dotfiles-powershell.json') -Value '{}'
        if (-not (Test-DotfilesPowerShellZipPresent)) { throw 'Managed ZIP was not detected.' }
    } finally { $env:LOCALAPPDATA = $previousLocalAppData }
    $previousNative = $env:ProgramW6432
    $previousProgramFiles = $env:ProgramFiles
    try {
        $env:ProgramW6432 = Join-Path $root 'native'
        $env:ProgramFiles = Join-Path $root 'x86'
        $nativePwsh = Join-Path $env:ProgramW6432 'PowerShell\7\pwsh.exe'
        New-Item -ItemType Directory -Path (Split-Path -Parent $nativePwsh) -Force | Out-Null
        Set-Content -LiteralPath $nativePwsh -Value 'fixture'
        $module = Get-Module Dotfiles.WindowsPowerShellZip
        if (-not (& $module { Test-DotfilesLegacyPowerShellPresent })) { throw 'Native 64-bit MSI was not detected from a 32-bit environment.' }
    } finally { $env:ProgramW6432 = $previousNative; $env:ProgramFiles = $previousProgramFiles }
    $previousLocalAppData = $env:LOCALAPPDATA
    try {
        $env:ProgramW6432 = Join-Path $root 'appx-native'
        $env:ProgramFiles = Join-Path $root 'appx-x86'
        $env:LOCALAPPDATA = Join-Path $root 'appx-local'
        $fixtureRepo = Join-Path $root 'bootstrap-repo'
        New-Item -ItemType Directory -Path (Join-Path $fixtureRepo 'windows') -Force | Out-Null
        # Only this fixture can run: it records calls without installing or changing PATH.
        @'
param([string]$Destination, [switch]$AddToPath)
if (-not $AddToPath) { throw 'Bootstrap did not request the user PATH entry.' }
Add-Content -LiteralPath (Join-Path (Split-Path -Parent $PSScriptRoot) 'calls.txt') -Value $Destination
'@ | Set-Content -LiteralPath (Join-Path $fixtureRepo 'windows\Install-PowerShellZip.ps1')
        & $module {
            param($FixtureRepo)
            $script:testAppxNames = @()
            $script:testAppxFailure = ''
            $script:testReply = ''
            $script:testPromptCount = 0
            function script:Get-AppxPackage {
                param($Name, $ErrorAction)
                if ($ErrorAction -ne 'Stop') { throw 'AppX lookup must stop on errors.' }
                if ($script:testAppxFailure -and $script:testAppxFailure -like $Name) { throw 'Simulated AppX query failure.' }
                foreach ($installedName in $script:testAppxNames) {
                    if ($installedName -like $Name) { [pscustomobject]@{ Name = $installedName } }
                }
            }
            function script:Read-Host {
                param($Prompt)
                $script:testPromptCount++
                return $script:testReply
            }
            foreach ($packageName in @('Microsoft.PowerShell', 'Microsoft.PowerShell-LTS')) {
                $script:testAppxNames = @($packageName)
                if (-not (Test-DotfilesLegacyPowerShellPresent)) { throw "Store package was not detected: $packageName" }
            }
            $script:testAppxNames = @()
            if (Test-DotfilesLegacyPowerShellPresent) { throw 'An empty AppX inventory must not be reported as PowerShell.' }
            $script:testAppxNames = @('Microsoft.WindowsTerminal')
            if (Test-DotfilesLegacyPowerShellPresent) { throw 'An unrelated Store package must not be reported as PowerShell.' }

            $script:testAppxNames = @('Microsoft.PowerShell-LTS')
            $callsPath = Join-Path $FixtureRepo 'calls.txt'
            $expectedDestination = Join-Path $env:LOCALAPPDATA 'Programs\PowerShell\7'
            $cases = @(
                @{ Name = 'dry run'; Arguments = @{ DryRun = $true }; Reply = ''; Prompts = 0; Calls = 0 }
                @{ Name = 'dry run with consent'; Arguments = @{ DryRun = $true; ExplicitMigration = $true }; Reply = ''; Prompts = 0; Calls = 0 }
                @{ Name = 'noninteractive without consent'; Arguments = @{ NonInteractive = $true }; Reply = ''; Prompts = 0; Calls = 0 }
                @{ Name = 'default refusal'; Arguments = @{}; Reply = ''; Prompts = 1; Calls = 0 }
                @{ Name = 'explicit refusal'; Arguments = @{}; Reply = 'n'; Prompts = 1; Calls = 0 }
                @{ Name = 'interactive confirmation'; Arguments = @{}; Reply = 'y'; Prompts = 1; Calls = 1 }
                @{ Name = 'explicit noninteractive consent'; Arguments = @{ NonInteractive = $true; ExplicitMigration = $true }; Reply = ''; Prompts = 0; Calls = 1 }
            )
            foreach ($case in $cases) {
                if (Test-Path -LiteralPath $callsPath) { Remove-Item -LiteralPath $callsPath }
                $script:testReply = $case.Reply
                $script:testPromptCount = 0
                $arguments = $case.Arguments
                Invoke-DotfilesPowerShellZipBootstrap -RepoRoot $FixtureRepo @arguments
                $calls = @()
                if (Test-Path -LiteralPath $callsPath) { $calls = @(Get-Content -LiteralPath $callsPath) }
                if ($calls.Count -ne $case.Calls -or $script:testPromptCount -ne $case.Prompts) {
                    throw "Incorrect bootstrap consent behavior: $($case.Name)"
                }
                if ($calls.Count -gt 0 -and $calls[0] -ne $expectedDestination) { throw 'Bootstrap used an unexpected ZIP destination.' }
                if (Test-Path -LiteralPath $expectedDestination) { throw 'The fixture must not install PowerShell.' }
            }

            Remove-Item -LiteralPath $callsPath
            $script:testPromptCount = 0
            foreach ($packageName in @('Microsoft.PowerShell', 'Microsoft.PowerShell-LTS')) {
                $script:testAppxFailure = $packageName
                $failed = $false
                try { Invoke-DotfilesPowerShellZipBootstrap -RepoRoot $FixtureRepo -NonInteractive -ExplicitMigration }
                catch {
                    if ($_.Exception.Message -ne 'Simulated AppX query failure.') { throw }
                    $failed = $true
                }
                if (-not $failed -or (Test-Path -LiteralPath $callsPath) -or $script:testPromptCount -ne 0) {
                    throw "AppX query failure must stop before prompting or installing: $packageName"
                }
            }
            $script:testAppxFailure = ''
            New-Item -ItemType Directory -Path $expectedDestination -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $expectedDestination '.dotfiles-powershell.json') -Value '{}'
            Set-Content -LiteralPath (Join-Path $expectedDestination 'pwsh.exe') -Value 'fixture'
            Invoke-DotfilesPowerShellZipBootstrap -RepoRoot $FixtureRepo -NonInteractive
            $calls = @(Get-Content -LiteralPath $callsPath)
            if ($calls.Count -ne 1 -or $calls[0] -ne $expectedDestination -or $script:testPromptCount -ne 0) {
                throw 'Updating an already managed ZIP must not request new coexistence consent.'
            }
        } $fixtureRepo
    } finally {
        $env:LOCALAPPDATA = $previousLocalAppData
        $env:ProgramW6432 = $previousNative
        $env:ProgramFiles = $previousProgramFiles
        Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'windows/Dotfiles.WindowsPowerShellZip.psm1') -Force
    }
    $target = Join-Path $root 'new\7'
    Install-DotfilesPowerShellZip -Destination $target -DryRun
    if (Test-Path -LiteralPath (Split-Path -Parent $target)) { throw 'Dry run created files.' }
    New-Item -ItemType Directory -Path $target -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $target 'keep.txt') -Value 'keep'
    $failed = $false
    try { Install-DotfilesPowerShellZip -Destination $target -DryRun } catch { $failed = $true }
    if (-not $failed -or (Get-Content -LiteralPath (Join-Path $target 'keep.txt')) -ne 'keep') { throw 'Unmanaged installation must be preserved.' }
    $newTarget = Join-Path $root 'bad-download\7'
    $failed = $false
    try { Install-DotfilesPowerShellZip -Destination $newTarget } catch { $failed = $true }
    if (-not $failed -or (Test-Path -LiteralPath $newTarget)) { throw 'A corrupt download must not be installed.' }
    Write-Host 'PowerShell ZIP safety tests passed.'
} finally {
    if ((Test-Path -LiteralPath $root) -and (Resolve-Path -LiteralPath $root).Path.StartsWith($tempPrefix, [StringComparison]::OrdinalIgnoreCase)) { Remove-Item -LiteralPath $root -Recurse -Force }
}
