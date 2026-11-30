[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:DOTFILES_DISPOSABLE_WINDOWS -ne '1' -or -not $env:RUNNER_TEMP) {
    throw 'This integration test requires a disposable GitHub-hosted Windows runner.'
}

$winget = (Get-Command winget.exe -ErrorAction Stop).Source
& $winget install --id Microsoft.PowerShell --exact --source winget --version 7.7.0.0 --installer-type msix --force --silent --accept-package-agreements --accept-source-agreements
if ($LASTEXITCODE -ne 0) { throw "PowerShell MSIX installation failed: $LASTEXITCODE" }
$packages = @(Get-AppxPackage -Name Microsoft.PowerShell -ErrorAction Stop)
if ($packages.Count -ne 1 -or $packages[0].Version.ToString() -ne '7.7.0.0') { throw 'Expected exactly one PowerShell 7.7 MSIX package.' }
$exe = Join-Path $packages[0].InstallLocation 'pwsh.exe'
if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { throw 'MSIX PowerShell executable is unavailable.' }

$signal = Join-Path $env:RUNNER_TEMP ('dotfiles-msix-stop-' + [guid]::NewGuid().ToString('N'))
$env:DOTFILES_MSIX_TEST_SIGNAL = $signal
$code = 'while (-not (Test-Path -LiteralPath $env:DOTFILES_MSIX_TEST_SIGNAL)) { Start-Sleep -Milliseconds 500 }'
$encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($code))
$child = Start-Process -FilePath $exe -ArgumentList '-NoLogo', '-NoProfile', '-NonInteractive', '-EncodedCommand', $encoded -WindowStyle Hidden -PassThru
try {
    Start-Sleep -Seconds 4
    if ($child.HasExited) { throw 'The MSIX test process exited before removal.' }
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $managerType = [Windows.Management.Deployment.PackageManager, Windows.Management.Deployment, ContentType=WindowsRuntime]
    $manager = [Activator]::CreateInstance($managerType)
    $option = [Windows.Management.Deployment.RemovalOptions]::DeferRemovalWhenPackagesAreInUse
    $operation = $manager.RemovePackageAsync($packages[0].PackageFullName, $option)
    $resultType = [Windows.Management.Deployment.DeploymentResult, Windows.Management.Deployment, ContentType=WindowsRuntime]
    $progressType = [Windows.Management.Deployment.DeploymentProgress, Windows.Management.Deployment, ContentType=WindowsRuntime]
    $converters = @([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.IsGenericMethodDefinition -and $_.GetGenericArguments().Count -eq 2 -and $_.GetParameters().Count -eq 1 })
    if ($converters.Count -ne 1) { throw 'Cannot identify the WinRT task converter.' }
    $task = $converters[0].MakeGenericMethod($resultType, $progressType).Invoke($null, @($operation))
    Start-Sleep -Seconds 5
    if ($child.HasExited) { throw 'Deferred removal interrupted the running MSIX process.' }
    if ($task.IsFaulted -or $task.IsCanceled) { throw "Deferred removal failed: $($task.Exception)" }
    Write-Host "MSIX process remained running; removal task status: $($task.Status)."

    [IO.File]::WriteAllText($signal, 'stop')
    if (-not $child.WaitForExit(60000)) { throw 'The MSIX test process did not exit after the stop signal.' }
    if (-not $task.Wait(120000)) { throw 'Deferred removal did not complete within two minutes.' }
    if ($task.IsFaulted -or $task.IsCanceled) { throw "Deferred removal failed: $($task.Exception)" }
    if (@(Get-AppxPackage -Name Microsoft.PowerShell -ErrorAction Stop).Count -ne 0) { throw 'MSIX registration is still present after removal completed.' }
    Write-Host 'Deferred MSIX removal preserved the running process and completed after it exited.'
} finally {
    if (-not $child.HasExited) { Stop-Process -InputObject $child -Force }
    $child.Dispose()
    Remove-Item Env:\DOTFILES_MSIX_TEST_SIGNAL -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $signal) { Remove-Item -LiteralPath $signal -Force }
}
