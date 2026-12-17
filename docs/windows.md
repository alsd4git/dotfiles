# Windows setup

[Back to the main README](../README.md)

The Windows path installs a shared PowerShell profile, applies the repository's Git defaults, copies the Windows package manifests, and manages selected Windows Terminal and application settings. It is usable but remains a preview because there is not yet a complete Windows uninstall workflow.

## Contents

- [Requirements](#requirements)
- [Fresh installation](#fresh-installation)
- [What the installer changes](#what-the-installer-changes)
- [Installer modes](#installer-modes)
- [Package manifests](#package-manifests)
- [Local configuration](#local-configuration)
- [Start Menu shortcuts](#start-menu-shortcuts)
- [Updating and rerunning](#updating-and-rerunning)
- [Backup and recovery](#backup-and-recovery)
- [Troubleshooting](#troubleshooting)
- [Verification](#verification)

## Requirements

- Windows with [WinGet](https://learn.microsoft.com/windows/package-manager/winget/) available through App Installer
- Windows PowerShell 5.1 or PowerShell 7
- Git for cloning the repository and applying the managed Git configuration
- Internet access when installing packages

Run the installer from a regular PowerShell session. WinGet can request elevation for individual packages that require it.

## Fresh installation

### 1. Install Git

Git is not included in a standard Windows installation. Install it with WinGet before attempting to clone this repository:

```powershell
winget install --id Git.Git --exact --source winget --accept-package-agreements --accept-source-agreements
```

Close and reopen PowerShell so the refreshed `PATH` is visible, then verify the installation:

```powershell
git --version
```

### 2. Clone the repository

```powershell
git clone https://github.com/alsd4git/dotfiles.git "$HOME\.dotfiles"
Set-Location "$HOME\.dotfiles"
```

### 3. Allow local scripts and profiles

The shared profile must be allowed to run in future PowerShell sessions:

```powershell
Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope CurrentUser
```

This is a persistent current-user setting. Review the effective policies with:

```powershell
Get-ExecutionPolicy -List
```

A domain or device-management policy can override `CurrentUser`. See the official [`Set-ExecutionPolicy` documentation](https://learn.microsoft.com/powershell/module/microsoft.powershell.security/set-executionpolicy) for the precedence rules.

### 4. Preview the changes

```powershell
.\install.ps1 -DryRun
```

To include every package group in the preview without answering prompts:

```powershell
.\install.ps1 -DryRun -Force
```

### 5. Run the installer

```powershell
.\install.ps1
```

The default run applies the managed configuration and then asks separately whether to install missing core, optional, and local private packages.

### 6. Start a new shell

Open a new PowerShell or Windows Terminal session after installation. The installer deliberately does not reload the active session in place.

## What the installer changes

The installer compares file contents before replacing them. When an existing target differs, it moves the old file to a timestamped `.bak.<timestamp>` path before writing the managed version.

| Area | Target | Behavior |
| --- | --- | --- |
| Shared PowerShell profile | `<Documents>\PowerShell\profile.ps1` | Copies [`windows/profile.ps1`](../windows/profile.ps1) for PowerShell 7 |
| PowerShell host profile | `<Documents>\PowerShell\Microsoft.PowerShell_profile.ps1` | Writes a small managed shim so the shared profile is loaded only once |
| Shared Windows PowerShell profile | `<Documents>\WindowsPowerShell\profile.ps1` | Copies the same shared profile for Windows PowerShell 5.1 |
| Windows PowerShell host profile | `<Documents>\WindowsPowerShell\Microsoft.PowerShell_profile.ps1` | Writes the same managed shim |
| Global Git ignore | `~\.gitignore_global` | Copies [`git/global.gitignore`](../git/global.gitignore) and sets `core.excludesfile` |
| Global Git defaults | User Git config | Merges the keys in [`git/defaults.conf`](../git/defaults.conf) without replacing the whole `.gitconfig` |
| Windows package state | `~\.config\dotfiles\windows\` | Copies the core and optional manifests plus the shared PowerShell package module |
| Private package scaffold | `~\.config\dotfiles\windows\packages.private.psd1` | Creates it from the public example only when it does not already exist |
| Local profile fragments | `~\.config\dotfiles\windows\profile.d\` | Creates the directory when missing |
| Windows Terminal | The detected Terminal `LocalState\settings.json` | Copies [`windows/terminal/settings.json`](../windows/terminal/settings.json) with backup |
| TrafficMonitor | Supported user-local and WinGet package paths | Copies [`windows/trafficmonitor/config.ini`](../windows/trafficmonitor/config.ini) with backup |

The Documents directory is resolved through Windows rather than assumed to be `C:\Users\<name>\Documents`, so redirected or OneDrive-backed Documents folders are respected.

Windows Terminal and TrafficMonitor configuration are currently copied during normal, `-Minimal`, and `-Sync` runs. Package selection only controls package installation; it does not disable these managed files.

## Installer modes

| Command | Behavior |
| --- | --- |
| `.\install.ps1` | Apply files and Git defaults, then ask about each package group |
| `.\install.ps1 -DryRun` | Preview files, Git changes, manifest selection, and missing packages without modifying the machine |
| `.\install.ps1 -Minimal` | Apply managed files and Git defaults but skip package installation |
| `.\install.ps1 -Sync` | Reconcile profiles, copied files, manifests, and Git defaults without installing packages |
| `.\install.ps1 -Force` | Answer yes to package-group prompts; installing the ZIP alongside an existing PowerShell or migrating standalone Node.js requires separate consent |
| `.\install.ps1 -Force -MigratePowerShellToZip` | Explicit opt-in to install the official ZIP alongside an existing PowerShell |
| `.\install.ps1 -Force -MigrateNodeToNvm` | Explicitly migrate standalone Node and its global npm packages using NVM adoption |
| `.\install.ps1 -y` | Alias for `-Force` |
| `.\install.ps1 -CleanBackups` | List backups in the currently supported cleanup scope and ask before deletion |
| `.\install.ps1 -RestoreGitDefaults` | Restore installer-managed Git values when they still match the values applied by the installer |

Important mode rules:

- `-Sync` cannot be combined with `-Minimal`, `-Force`, or `-CleanBackups`.
- `-RestoreGitDefaults` is a dedicated operation and cannot be combined with installation options.
- `-DryRun` can be combined with `-Force` or `-Sync` for a non-destructive full preview.
- `-Force` opts into package groups but does not authorize installing the ZIP alongside an existing PowerShell; use `-MigratePowerShellToZip` or confirm interactively.
- `-MigratePowerShellToZip` is incompatible with `-Minimal`, `-Sync`, `-RestoreGitDefaults`, and `-CleanBackups`.
- `-Force` opts into package groups, not removal of an existing runtime. Node.js migration requires its own prompt or `-MigrateNodeToNvm`.
- `-MigrateNodeToNvm` cannot be combined with `-Minimal`, `-Sync`, or `-RestoreGitDefaults`.

## Package manifests

The package inventory is split by intent:

| Manifest | Purpose |
| --- | --- |
| [`windows/packages.psd1`](../windows/packages.psd1) | Conservative public core: Git, PowerShell, Windows Terminal, prompt/font support, and common CLI tools |
| [`windows/packages.optional.psd1`](../windows/packages.optional.psd1) | Public-safe desktop applications and additional development/media utilities |
| `~\.config\dotfiles\windows\packages.private.psd1` | Machine-specific or private packages that must not be committed |

[`windows/Dotfiles.WindowsPackages.psm1`](../windows/Dotfiles.WindowsPackages.psm1) is shared by the installer and installed profile. It normalizes manifest entries, discovers core/optional/private manifests, and checks whether packages are already installed.

Both `Winget` and `NpmGlobal` sections are supported. The public `NpmGlobal` sections are intentionally empty so machine-specific global npm tools are not encoded into the repository.

A WinGet entry can be either a package ID string or a structured entry with an explicit source. The installer uses exact package IDs and installs only packages it does not detect as already present.

### PowerShell 7: official ZIP

The Windows installer uses the official stable PowerShell ZIP at `%LOCALAPPDATA%\Programs\PowerShell\7\pwsh.exe`. It verifies the GitHub release checksum, the Microsoft executable signature and the installed version. Existing MSI and Store packages are kept. If either is present, installation requires confirmation or `-MigratePowerShellToZip`; `-Force` alone is not consent.

From Windows PowerShell 5.1, install or update without running the full dotfiles installer:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\windows\Install-PowerShellZip.ps1 -AddToPath
```

The command installs the latest stable release. It does not update automatically; rerun it for updates. An unmanaged destination is never replaced. Updates keep the previous installation in a sibling `7.previous.*` directory for manual rollback. Close sessions using that directory before updating. Use `-DryRun` to preview the chosen release without writing files.

The ZIP directory is added to the user PATH. Windows places machine PATH entries before user entries, so an existing MSI may still win when resolving `pwsh`; check `where.exe pwsh` in a fresh terminal or SSH session and use the full ZIP path if needed. The installer does not change `sshd`, `DefaultShell`, machine PATH or existing PowerShell packages. See [Microsoft's installation guide](https://learn.microsoft.com/powershell/scripting/install/install-powershell-on-windows).

For a real installation and update test, including an update while PowerShell is running, start the `Shell Quality` workflow with `windows_zip_integration=true` on a disposable GitHub-hosted Windows runner. This opt-in test downloads the official release and writes only to the runner's temporary directory.

### Node.js: NVM for Windows v2

The public core installs **NVM for Windows v2** (`AuthorSoftware.NVMWindows`) in place of standalone `OpenJS.NodeJS.LTS`. The bootstrap pins NVM **2.0.1**, which is available in WinGet and code-signed. On a clean machine it installs and activates the latest Node LTS with `nvm install lts` and `nvm use lts`.

- **No Node or NVM:** install NVM and Node LTS, then open a new PowerShell session.
- **NVM v2 already present:** keep a valid selected/default Node version unchanged. If there is no default, install and activate Node LTS; if the installation cannot be inspected reliably, stop without changing the default.
- **WinGet-managed standalone Node.js (`OpenJS.NodeJS.LTS` or `OpenJS.NodeJS`):** offer migration with a default answer of No.
- **`-Force`:** selects package groups, but does not authorize migration without `-MigrateNodeToNvm`.
- **Unrecognized standalone Node, NVM v1, Scoop/fnm/Volta, or another Node executable on PATH:** skip automatic changes and explain the conflict. Clean up manually and rerun.

An approved migration saves an npm inventory and a file backup before invoking the community NVM installer with adoption. NVM copies the existing version and global modules; it can uninstall standalone Node during installation, before this bootstrap verifies the replacement. The bootstrap checks the adopted version and saved package versions before attempting to remove any standalone package still present. See the [NVM installer documentation](https://docs.nvm-windows.com/install/installers/).

If NVM and standalone Node are both present, including after an incomplete migration, the bootstrap only removes the remaining standalone package when the NVM default and its executable report the original Node version recorded in the inventory and the global package versions match. A different default stops the migration without switching it or removing the standalone package.

The inventory records the original Node executable and version plus global package names and versions. Separately, a `node-files-*` backup under `%LOCALAPPDATA%\dotfiles\node-migration` contains the standalone Node directory, the actual npm global prefix, file hashes, timestamps, owners, groups and access-control lists. Audit rules (SACLs) and hard-link relationships are not captured. Close programs that change those directories before migration. Migration stops before adoption if the backup cannot be created or checked, including insufficient space, inaccessible files, reparse points, alternate streams, or encrypted/offline files. It does not follow linked packages; resolve those cases manually before retrying. The inventory alone does not contain file data.

When NVM is not already installed, its Community installer adopts globals from `%APPDATA%\npm` only. If the standalone npm uses a custom global prefix, the bootstrap stops before installing NVM; migrate those globals manually rather than relying on upstream adoption.

If adoption fails, preserve the backup and inspect `nvm default`, the original directories and PATH before retrying. The backup is not restored automatically. To recover to **new, empty paths**, import `windows/Dotfiles.WindowsNodeBackup.psm1` from this repository and call `Restore-DotfilesNodeFileBackup -ManifestPath <manifest.json> -RuntimeDestination <new-node-path> -GlobalDestination <new-global-prefix>`. The helper checks file hashes before and after copying, restores recorded security descriptors, and refuses existing destinations. Choose destinations under the original parent directories so inherited permissions can be reproduced; restoring to protected locations or applying original ownership and ACLs may require an elevated shell. Verify the recovered Node and globals before manually deciding how to repair registrations and PATH; copying files does not reinstall the original WinGet package.

For an existing NVM installation, the bootstrap verifies that the configured default points to a working Node executable reporting the expected version. If NVM still reports an installed default that cannot be verified, the bootstrap stops rather than replacing it silently. Inspect `nvm default` and `nvm list`, then select an installed version with `nvm use <version>` or reinstall the intended version before retrying.

After installation or migration, the bootstrap ensures NVM and its `.nodejs` entry point are present in the user PATH. If another Node executable takes precedence through the machine PATH, it stops and reports the conflict instead of changing the machine PATH. Start a new shell after a PATH change.

If WinGet cannot remove the old runtime, the installer reports an incomplete migration, returns a failure, and leaves the state for manual repair rather than deleting files. Explicit noninteractive migration also fails instead of silently skipping when unsupported Node/NVM installations are detected. The earlier executable may continue to shadow NVM on PATH. Close and reopen PowerShell, then verify:

```powershell
nvm --version
nvm default
where.exe node
Get-Command node -All
node --version
npm --version
nvm doctor
```

There should not be a standalone `Program Files\nodejs\node.exe` shadowing NVM. To recover, inspect `winget list --id AuthorSoftware.NVMWindows --exact` and `winget list --id OpenJS.NodeJS.LTS --exact`, preserve the saved inventory, and manually uninstall the unwanted manager before reinstalling your previous Node version if needed.

This repo does not require a root `.nvmrc`; individual Node projects can maintain their own. The shared `npmupg` function continues to operate on whichever Node version is active.

## Incoming SSH keys

Run `.\scripts\import-ssh-keys.ps1 -Provider github -Username USERNAME -DryRun` to preview; omit `-DryRun` to confirm an import. `gitlab` is also supported. The helper requires `ssh-keygen`, checks fingerprints and ACLs, and refuses reparse points. It does not modify sshd configuration, start the service, or open the firewall.

When the effective `AuthorizedKeysFile` cannot be determined, inspect `sshd_config` and explicitly select `-Destination User` or `-Destination Administrators`. The latter is a shared file for administrator accounts, requires an elevated shell for writes, and only permits SYSTEM and Administrators ACL entries. An unusual custom path is not written automatically. Existing keys are preserved and a backup is made on replacement. Removing a key from the provider does not revoke access here; remove its line manually.

## Local configuration

### PowerShell overlays

The shared profile loads local configuration at the end, so local files can override public defaults without modifying the repository.

The default order is:

1. `~\.config\dotfiles\windows\profile.d\*.ps1`, sorted by filename
2. `~\.private_profile.ps1`

Copy [`windows/profile.local.example.ps1`](../windows/profile.local.example.ps1) as a starting point:

```powershell
Copy-Item .\windows\profile.local.example.ps1 "$HOME\.private_profile.ps1"
```

For multiple ordered fragments:

```powershell
Copy-Item .\windows\profile.local.example.ps1 "$HOME\.config\dotfiles\windows\profile.d\90-local.ps1"
```

Set `DOTFILES_WINDOWS_PROFILE_DIR` when the fragment directory must live somewhere else.

### Private packages

The first installer run creates this local-only scaffold when it is missing:

```text
~\.config\dotfiles\windows\packages.private.psd1
```

Keep credentials, internal package identifiers, and machine-specific choices out of the tracked public manifests.

## Start Menu shortcuts

Some portable or WinGet-installed applications do not create useful Start Menu shortcuts. Run the curated helper after package installation:

```powershell
.\windows\start-menu-shortcuts.ps1
```

After a package upgrade moves an executable, repair an existing shortcut with:

```powershell
.\windows\start-menu-shortcuts.ps1 -Repair
```

The script currently knows selected package-specific executable locations; it is not a general shortcut generator for every manifest entry.

## Updating and rerunning

Update the repository first:

```powershell
git -C "$HOME\.dotfiles" pull --ff-only
Set-Location "$HOME\.dotfiles"
```

Preview and apply configuration-only reconciliation:

```powershell
.\install.ps1 -DryRun -Sync
.\install.ps1 -Sync
```

Run the normal installer again when newly added packages should be considered:

```powershell
.\install.ps1
```

Reruns are content-aware for managed files and check package presence before attempting installation.

## Backup and recovery

### File backups

A replaced file is moved beside its original target with a name such as:

```text
profile.ps1.bak.<timestamp>
settings.json.bak.<timestamp>
```

Restore a file by moving the managed version aside and renaming the desired backup to its original name.

### Current cleanup limitation

`-CleanBackups` currently scans only the top level of `$HOME` for `*.bak.*` files. It does not recurse into Documents, AppData, Windows Terminal, or TrafficMonitor directories, where several installer backups can exist.

Treat the command as a limited helper rather than a complete backup manager. Inspect nested backups manually before deleting them. A future installer change should record every Windows backup in a manifest, matching the safer Unix behavior.

### Git defaults

Before the first Git configuration change, the installer stores previous values in:

```text
~\.config\dotfiles\installer-state\git-config.before.windows.json
```

Restore them with:

```powershell
.\install.ps1 -RestoreGitDefaults
```

For safety, a Git key is left unchanged when its current value no longer matches the value previously applied by the installer.

### No complete uninstall yet

The Windows path does not currently remove profiles, copied manifests, Terminal settings, TrafficMonitor configuration, or overlay directories automatically. Restore backed-up files and remove managed copies manually when a full rollback is required.

## Troubleshooting

### `winget` is not available

WinGet is supplied through App Installer. Update or install App Installer, then open a new PowerShell session.

On a newly provisioned Windows account where App Installer exists but WinGet has not registered yet, request registration with:

```powershell
Add-AppxPackage -RegisterByFamilyName -MainPackage Microsoft.DesktopAppInstaller_8wekyb3d8bbwe
```

Then verify:

```powershell
winget --version
```

See Microsoft's [WinGet installation and troubleshooting documentation](https://learn.microsoft.com/windows/package-manager/winget/) for current platform requirements.

### `git` is not found after WinGet installation

Close every open PowerShell/Terminal window and start a new session. Then run:

```powershell
git --version
Get-Command git
```

If the command is still unavailable, inspect the Git installation with:

```powershell
winget list --id Git.Git --exact
```

### Script execution is blocked

Inspect the effective policy order:

```powershell
Get-ExecutionPolicy -List
```

Apply the current-user policy again when it is not overridden by Group Policy:

```powershell
Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope CurrentUser
```

Do not permanently switch the machine to `Bypass` merely to run this repository.

### The new profile is not loaded

Open a new PowerShell session. If an older version of the profile is already active and provides `rld`, run:

```powershell
rld
```

Check the profile paths PowerShell is using:

```powershell
$PROFILE | Format-List * -Force
```

### Windows Terminal settings changed unexpectedly

The installer manages the detected Terminal `settings.json`. Look for the adjacent timestamped backup and restore it manually, or edit [`windows/terminal/settings.json`](../windows/terminal/settings.json) before the next sync.

Keep machine-specific Terminal profiles outside the tracked template; the managed file is intentionally a minimal shared baseline.

### A package installation fails

Inspect the exact manifest ID and ask WinGet for details:

```powershell
winget show --id Git.Git --exact --source winget
```

Run the installer again after correcting the package source or local WinGet state. Successful and already-installed packages are skipped on subsequent runs.

## Verification

Open a new PowerShell session and run:

```powershell
Get-Command git, winget, aa, l, gl, npmupg -ErrorAction SilentlyContinue
git config --global --get core.excludesfile
git config --global --get init.defaultBranch
```

Run the repository smoke test with PowerShell 7:

```powershell
pwsh -File .\tests\windows-smoke.ps1
```

The smoke test parses PowerShell sources and runs isolated module tests. Its installer lifecycle checks run only when `DOTFILES_DISPOSABLE_WINDOWS=1` is set in a disposable Windows environment; they invoke `-Sync` and `-RestoreGitDefaults` and must not be run on the host.
