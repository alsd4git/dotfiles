[CmdletBinding()]
param(
    [string]$Destination = (Join-Path $env:LOCALAPPDATA 'Programs\PowerShell\7'),
    [switch]$DryRun,
    [switch]$AddToPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

function Add-DotfilesPowerShellZipPath {
    param([string]$Destination)
    $current = [Environment]::GetEnvironmentVariable('Path', 'User')
    $entries = @($current -split ';' | Where-Object { $_ -and -not $_.TrimEnd('\').Equals($Destination, [StringComparison]::OrdinalIgnoreCase) })
    [Environment]::SetEnvironmentVariable('Path', ((@($Destination) + $entries) -join ';'), 'User')
    Write-Host 'Added the ZIP directory to the user PATH. Machine PATH entries can take precedence.'
}

function Move-DotfilesStagedPowerShellZip {
    param([string]$Source, [string]$Destination)
    [IO.Directory]::Move($Source, $Destination)
}

function Install-DotfilesPowerShellZip {
    param([string]$Destination, [switch]$DryRun, [switch]$AddToPath)

    if ($env:OS -ne 'Windows_NT') { throw 'PowerShell ZIP installation requires Windows.' }
    $destinationPath = [IO.Path]::GetFullPath($Destination).TrimEnd('\')
    $parent = Split-Path -Parent $destinationPath
    if (-not $parent -or $destinationPath -eq [IO.Path]::GetPathRoot($destinationPath).TrimEnd('\')) { throw 'Invalid destination.' }
    $marker = Join-Path $destinationPath '.dotfiles-powershell.json'
    if (Test-Path -LiteralPath $destinationPath) {
        $existing = Get-Item -LiteralPath $destinationPath -Force
        if (($existing.Attributes -band [IO.FileAttributes]::ReparsePoint) -or -not (Test-Path -LiteralPath $marker -PathType Leaf)) {
            throw "Refusing to replace an unmanaged or linked destination: $destinationPath"
        }
        if ($PSHOME.TrimEnd('\').Equals($destinationPath, [StringComparison]::OrdinalIgnoreCase)) {
            throw 'Run the update from Windows PowerShell 5.1 or a different PowerShell installation.'
        }
    }

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $release = Invoke-RestMethod -Uri 'https://api.github.com/repos/PowerShell/PowerShell/releases/latest' -Headers @{ 'User-Agent' = 'dotfiles-powershell-update' } -ErrorAction Stop
    if ($release.prerelease -or $release.tag_name -notmatch '^v(\d+\.\d+\.\d+)$') { throw 'Unexpected PowerShell release metadata.' }
    $version = $Matches[1]
    $architecture = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
    $architecture = switch -Regex ($architecture) { '^AMD64$' { 'x64'; break } '^ARM64$' { 'arm64'; break } '^x86$' { 'x86'; break } default { throw "Unsupported architecture: $architecture" } }
    $name = "PowerShell-$version-win-$architecture.zip"
    $assets = @($release.assets | Where-Object { $_.name -ceq $name })
    if ($assets.Count -ne 1 -or $assets[0].digest -notmatch '^sha256:([a-fA-F0-9]{64})$') { throw 'Missing or invalid release checksum.' }
    $expectedHash = $Matches[1]
    $url = "https://github.com/PowerShell/PowerShell/releases/download/v$version/$name"
    if ($assets[0].browser_download_url -cne $url) { throw 'Unexpected release download URL.' }
    Write-Host "PowerShell $version -> $destinationPath"
    if ($DryRun) { return }
    if (Test-Path -LiteralPath $marker -PathType Leaf) {
        $installed = Get-Content -LiteralPath $marker -Raw | ConvertFrom-Json
        if ($installed.Version -eq $version) {
            $currentExe = Join-Path $destinationPath 'pwsh.exe'
            $currentSignature = Get-AuthenticodeSignature -LiteralPath $currentExe
            $currentVersion = @(& $currentExe -NoLogo -NoProfile -NonInteractive -Command '$PSVersionTable.PSVersion.ToString()')
            if ($currentSignature.Status -eq 'Valid' -and $currentSignature.SignerCertificate.Subject -match '(^|,\s*)O=Microsoft Corporation(,|$)' -and $LASTEXITCODE -eq 0 -and $currentVersion.Count -eq 1 -and $currentVersion[0] -eq $version) {
                Write-Host 'Already up to date.'
                if ($AddToPath) { Add-DotfilesPowerShellZipPath -Destination $destinationPath }
                return
            }
            throw 'Existing PowerShell installation failed validation; inspect it before retrying.'
        }
    }

    New-Item -ItemType Directory -Path $parent -Force | Out-Null
    try { $lock = [IO.File]::Open((Join-Path $parent '.dotfiles-pwsh-update.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
    catch { throw 'Another PowerShell ZIP update is running or the update lock is inaccessible.' }
    $work = Join-Path $parent ('.dotfiles-pwsh-' + [guid]::NewGuid().ToString('N'))
    try {
        New-Item -ItemType Directory -Path $work | Out-Null
        $archive = Join-Path $work $name
        Invoke-WebRequest -Uri $url -OutFile $archive -UseBasicParsing
        if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $expectedHash) { throw 'PowerShell archive checksum mismatch.' }
        $staged = Join-Path $work 'staged'
        Expand-Archive -LiteralPath $archive -DestinationPath $staged
        $executable = Join-Path $staged 'pwsh.exe'
        $signature = Get-AuthenticodeSignature -LiteralPath $executable
        if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(^|,\s*)O=Microsoft Corporation(,|$)') { throw 'PowerShell executable signature is not trusted Microsoft code.' }
        $actual = @(& $executable -NoLogo -NoProfile -NonInteractive -Command '$PSVersionTable.PSVersion.ToString()')
        if ($LASTEXITCODE -ne 0 -or $actual.Count -ne 1 -or $actual[0] -ne $version) { throw 'Downloaded PowerShell did not report the expected version.' }
        @{ Version = $version; Source = $url } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $staged '.dotfiles-powershell.json') -Encoding UTF8

        $backup = $null
        if (Test-Path -LiteralPath $destinationPath) {
            if (((Get-Item -LiteralPath $destinationPath -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) -or -not (Test-Path -LiteralPath $marker -PathType Leaf)) { throw 'Destination changed while downloading.' }
            $backup = "$destinationPath.previous.$([guid]::NewGuid().ToString('N'))"
            Move-Item -LiteralPath $destinationPath -Destination $backup
        }
        try { Move-DotfilesStagedPowerShellZip -Source $staged -Destination $destinationPath }
        catch {
            if ($backup -and -not (Test-Path -LiteralPath $destinationPath)) { Move-Item -LiteralPath $backup -Destination $destinationPath }
            throw
        }
        if ($backup) { Write-Host "Previous installation preserved: $backup" }
        Write-Host "Installed: $(Join-Path $destinationPath 'pwsh.exe')"
        if ($AddToPath) { Add-DotfilesPowerShellZipPath -Destination $destinationPath }
    } finally {
        try {
            if (Test-Path -LiteralPath $work) {
                $resolvedWork = (Resolve-Path -LiteralPath $work).Path
                if ((Split-Path -Parent $resolvedWork) -eq $parent -and (Split-Path -Leaf $resolvedWork) -match '^\.dotfiles-pwsh-[a-f0-9]{32}$' -and -not ((Get-Item -LiteralPath $work -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    Remove-Item -LiteralPath $resolvedWork -Recurse -Force
                }
            }
        } finally { $lock.Dispose() }
    }
}

if ($MyInvocation.InvocationName -ne '.') { Install-DotfilesPowerShellZip -Destination $Destination -DryRun:$DryRun -AddToPath:$AddToPath }
