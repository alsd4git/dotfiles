Set-StrictMode -Version Latest

function Test-DotfilesPowerShellZipPresent {
    $directory = Join-Path $env:LOCALAPPDATA 'Programs\PowerShell\7'
    return (Test-Path -LiteralPath (Join-Path $directory '.dotfiles-powershell.json') -PathType Leaf) -and
        (Test-Path -LiteralPath (Join-Path $directory 'pwsh.exe') -PathType Leaf)
}

function Test-DotfilesLegacyPowerShellPresent {
    $programFiles = [Environment]::GetEnvironmentVariable('ProgramW6432')
    if ([string]::IsNullOrWhiteSpace($programFiles)) { $programFiles = $env:ProgramFiles }
    if ([string]::IsNullOrWhiteSpace($programFiles)) { throw 'Cannot determine Program Files directory.' }
    if (Test-Path -LiteralPath (Join-Path $programFiles 'PowerShell\7\pwsh.exe')) { return $true }
    foreach ($packageName in @('Microsoft.PowerShell', 'Microsoft.PowerShell-LTS')) {
        if (Get-AppxPackage -Name $packageName -ErrorAction Stop) { return $true }
    }
    return $false
}

function Invoke-DotfilesPowerShellZipBootstrap {
    param([string]$RepoRoot, [switch]$DryRun, [switch]$NonInteractive, [switch]$ExplicitMigration)
    $destination = Join-Path $env:LOCALAPPDATA 'Programs\PowerShell\7'
    $marker = Join-Path $destination '.dotfiles-powershell.json'
    $legacy = Test-DotfilesLegacyPowerShellPresent
    if ($legacy -and -not (Test-Path -LiteralPath $marker) -and -not $ExplicitMigration) {
        if ($DryRun) { Write-Host '  Would ask before installing the portable PowerShell ZIP alongside an existing installation.'; return }
        if ($NonInteractive) { Write-Warning 'Existing PowerShell detected; use -MigratePowerShellToZip to install the ZIP alongside it.'; return }
        if ((Read-Host '  Install the official PowerShell ZIP alongside the existing installation? [y/N]') -notmatch '^[Yy]$') { return }
    }
    if ($DryRun) { Write-Host "  Would install or update PowerShell ZIP in $destination."; return }
    & (Join-Path $RepoRoot 'windows\Install-PowerShellZip.ps1') -Destination $destination -AddToPath
}

Export-ModuleMember -Function Invoke-DotfilesPowerShellZipBootstrap, Test-DotfilesPowerShellZipPresent
