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
$exe = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\pwsh.exe'
if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { throw 'MSIX PowerShell execution alias is unavailable.' }
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class DotfilesPackageIdentity {
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr OpenProcess(uint access, bool inherit, int id);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetPackageFullName(IntPtr process, ref uint length, StringBuilder name);
    [DllImport("kernel32.dll")]
    private static extern bool CloseHandle(IntPtr handle);
    public static string Get(int id) {
        IntPtr process = OpenProcess(0x1000, false, id);
        if (process == IntPtr.Zero) throw new System.ComponentModel.Win32Exception();
        try {
            uint length = 0;
            int result = GetPackageFullName(process, ref length, null);
            if (result != 122) throw new InvalidOperationException("Package identity query failed: " + result);
            var name = new StringBuilder((int)length);
            result = GetPackageFullName(process, ref length, name);
            if (result != 0) throw new InvalidOperationException("Package identity query failed: " + result);
            return name.ToString();
        } finally { CloseHandle(process); }
    }
}
'@

$signal = Join-Path $env:RUNNER_TEMP ('dotfiles-msix-stop-' + [guid]::NewGuid().ToString('N'))
$env:DOTFILES_MSIX_TEST_SIGNAL = $signal
$code = 'while (-not (Test-Path -LiteralPath $env:DOTFILES_MSIX_TEST_SIGNAL)) { Start-Sleep -Milliseconds 500 }'
$encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($code))
$child = Start-Process -FilePath $exe -ArgumentList '-NoLogo', '-NoProfile', '-NonInteractive', '-EncodedCommand', $encoded -WindowStyle Hidden -PassThru
try {
    Start-Sleep -Seconds 4
    if ($child.HasExited) { throw 'The MSIX test process exited before removal.' }
    $identity = [DotfilesPackageIdentity]::Get($child.Id)
    if ($identity -cne $packages[0].PackageFullName) { throw "Unexpected process package identity: $identity" }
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
    $registeredWhileRunning = @(Get-AppxPackage -Name Microsoft.PowerShell -ErrorAction Stop).Count
    if ($registeredWhileRunning -ne 1) { throw 'The package registration was removed while the process was running.' }
    Write-Host "MSIX process remained running; removal task status: $($task.Status); registrations: $registeredWhileRunning."

    [IO.File]::WriteAllText($signal, 'stop')
    if (-not $child.WaitForExit(60000)) { throw 'The MSIX test process did not exit after the stop signal.' }
    if ($child.ExitCode -ne 0) { throw "The MSIX process did not exit cleanly: $($child.ExitCode)" }
    if (-not $task.Wait(120000)) { throw 'Deferred removal did not complete within two minutes.' }
    if ($task.IsFaulted -or $task.IsCanceled) { throw "Deferred removal failed: $($task.Exception)" }
    $deadline = [DateTime]::UtcNow.AddSeconds(120)
    while (@(Get-AppxPackage -Name Microsoft.PowerShell -ErrorAction Stop).Count -ne 0 -and [DateTime]::UtcNow -lt $deadline) { Start-Sleep -Seconds 2 }
    if (@(Get-AppxPackage -Name Microsoft.PowerShell -ErrorAction Stop).Count -ne 0) { throw 'MSIX registration is still present two minutes after the test process exited.' }
    Write-Host 'Deferred MSIX removal preserved the running process through its clean exit; the package is no longer registered.'
} finally {
    if (-not $child.HasExited) { Stop-Process -InputObject $child -Force }
    $child.Dispose()
    Remove-Item Env:\DOTFILES_MSIX_TEST_SIGNAL -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $signal) { Remove-Item -LiteralPath $signal -Force }
}
