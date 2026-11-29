[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

if ($env:GITHUB_ACTIONS -ne 'true' -or $env:DOTFILES_DISPOSABLE_WINDOWS -ne '1' -or -not $env:RUNNER_TEMP) {
    throw 'This integration test requires a disposable GitHub-hosted Windows runner.'
}
$tempRoot = [IO.Path]::GetFullPath($env:RUNNER_TEMP).TrimEnd('\')
$root = Join-Path $tempRoot ('dotfiles-pwsh-integration-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root | Out-Null
$root = (Resolve-Path -LiteralPath $root).Path
if ((Split-Path -Parent $root) -ne $tempRoot -or (Split-Path -Leaf $root) -notmatch '^dotfiles-pwsh-integration-[a-f0-9]{32}$') { throw 'Unexpected test directory.' }

. (Join-Path (Split-Path -Parent $PSScriptRoot) 'windows/Install-PowerShellZip.ps1')
try {
    $target = Join-Path $root '7'
    Install-DotfilesPowerShellZip -Destination $target -DryRun
    if (Test-Path -LiteralPath $target) { throw 'Dry run created an installation.' }
    Install-DotfilesPowerShellZip -Destination $target
    $exe = Join-Path $target 'pwsh.exe'
    $marker = Join-Path $target '.dotfiles-powershell.json'
    $version = (Get-Content -LiteralPath $marker -Raw | ConvertFrom-Json).Version
    $output = @(& $exe -NoLogo -NoProfile -NonInteractive -Command '$PSVersionTable.PSVersion.ToString()')
    if ($LASTEXITCODE -ne 0 -or $output.Count -ne 1 -or $output[0] -ne $version) { throw 'Installed PowerShell failed verification.' }

    Install-DotfilesPowerShellZip -Destination $target
    if (@(Get-ChildItem -LiteralPath $root -Directory -Filter '7.previous.*').Count -ne 0) { throw 'Idempotent update created a backup.' }

    @{ Version = '0.0.0'; Source = 'integration fixture' } | ConvertTo-Json | Set-Content -LiteralPath $marker -Encoding UTF8
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes('while ($true) { Start-Sleep -Seconds 30 }'))
    $running = Start-Process -FilePath $exe -ArgumentList '-NoLogo', '-NoProfile', '-NonInteractive', '-EncodedCommand', $encoded -WindowStyle Hidden -PassThru
    try {
        Start-Sleep -Seconds 2
        if ($running.HasExited) { throw 'The test PowerShell process exited prematurely.' }
        $updated = $false
        try { Install-DotfilesPowerShellZip -Destination $target; $updated = $true }
        catch { Write-Host "Update failed while a process was active; verifying recovery: $($_.Exception.Message)" }
        if ($running.HasExited) { throw 'The test PowerShell process exited before the update attempt finished.' }
    } finally {
        if (-not $running.HasExited) { Stop-Process -InputObject $running -Force }
        $running.WaitForExit()
        $running.Dispose()
    }
    if (-not $updated) {
        $output = @(& $exe -NoLogo -NoProfile -NonInteractive -Command '$PSVersionTable.PSVersion.ToString()')
        if ($LASTEXITCODE -ne 0 -or $output.Count -ne 1 -or $output[0] -ne $version) { throw 'A failed update did not leave the prior installation usable.' }
        Install-DotfilesPowerShellZip -Destination $target
    }
    $backups = @(Get-ChildItem -LiteralPath $root -Directory -Filter '7.previous.*')
    if ($backups.Count -ne 1 -or -not (Test-Path -LiteralPath (Join-Path $backups[0].FullName 'pwsh.exe'))) { throw 'Update did not preserve the previous installation.' }
    $output = @(& $exe -NoLogo -NoProfile -NonInteractive -Command '$PSVersionTable.PSVersion.ToString()')
    if ($LASTEXITCODE -ne 0 -or $output.Count -ne 1 -or $output[0] -ne $version) { throw 'Updated PowerShell failed verification.' }

    # Deny creation inside the disposable test directory, then restore its ACL.
    @{ Version = '0.0.0'; Source = 'permission fixture' } | ConvertTo-Json | Set-Content -LiteralPath $marker -Encoding UTF8
    $beforeHash = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash
    $originalAcl = Get-Acl -LiteralPath $root
    $restrictedAcl = Get-Acl -LiteralPath $root
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $rule = New-Object Security.AccessControl.FileSystemAccessRule($sid, 'CreateFiles,CreateDirectories', 'None', 'None', 'Deny')
    [void]$restrictedAcl.AddAccessRule($rule)
    Set-Acl -LiteralPath $root -AclObject $restrictedAcl
    try {
        $denied = $false
        try { [IO.File]::WriteAllText((Join-Path $root 'permission-probe'), 'test') } catch { $denied = $true }
        if (-not $denied) { throw 'The permission fixture did not deny writes.' }
        $failed = $false
        try { Install-DotfilesPowerShellZip -Destination $target } catch { $failed = $true }
        if (-not $failed) { throw 'An update without write permissions unexpectedly succeeded.' }
    } finally { Set-Acl -LiteralPath $root -AclObject $originalAcl }
    if ((Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash -ne $beforeHash) { throw 'Permission failure changed the existing executable.' }
    $output = @(& $exe -NoLogo -NoProfile -NonInteractive -Command '$PSVersionTable.PSVersion.ToString()')
    if ($LASTEXITCODE -ne 0 -or $output.Count -ne 1 -or $output[0] -ne $version) { throw 'Permission failure left PowerShell unusable.' }
    Install-DotfilesPowerShellZip -Destination $target
    Write-Host 'Windows ZIP permission failure and retry passed.'

    # Inject an error after the old installation has been moved aside.
    @{ Version = '0.0.0'; Source = 'rollback fixture' } | ConvertTo-Json | Set-Content -LiteralPath $marker -Encoding UTF8
    $beforeHash = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash
    $backupCount = @(Get-ChildItem -LiteralPath $root -Directory -Filter '7.previous.*').Count
    $originalMove = (Get-Item Function:\Move-DotfilesStagedPowerShellZip).ScriptBlock
    function Move-DotfilesStagedPowerShellZip { param($Source, $Destination) throw 'Simulated final move failure.' }
    try {
        $failed = $false
        try { Install-DotfilesPowerShellZip -Destination $target }
        catch { if ($_.Exception.Message -match 'Simulated final move failure') { $failed = $true } else { throw } }
        if (-not $failed) { throw 'Expected the injected final move failure.' }
    } finally { Set-Item -Path Function:\Move-DotfilesStagedPowerShellZip -Value $originalMove }
    if (-not (Test-Path -LiteralPath $exe) -or (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash -ne $beforeHash) { throw 'Rollback did not restore the previous executable.' }
    if (@(Get-ChildItem -LiteralPath $root -Directory -Filter '7.previous.*').Count -ne $backupCount) { throw 'Rollback left an extra displaced installation.' }
    $output = @(& $exe -NoLogo -NoProfile -NonInteractive -Command '$PSVersionTable.PSVersion.ToString()')
    if ($LASTEXITCODE -ne 0 -or $output.Count -ne 1 -or $output[0] -ne $version) { throw 'PowerShell was unusable after rollback.' }
    Install-DotfilesPowerShellZip -Destination $target
    Write-Host 'Windows ZIP rollback and retry passed.'
    Write-Host 'Windows ZIP installation, idempotence, and update integration passed.'
} finally {
    if ((Test-Path -LiteralPath $root) -and (Split-Path -Parent (Resolve-Path -LiteralPath $root).Path) -eq $tempRoot -and (Split-Path -Leaf $root) -match '^dotfiles-pwsh-integration-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
