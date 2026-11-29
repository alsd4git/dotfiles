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
