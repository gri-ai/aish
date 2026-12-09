# Install aish for PowerShell (5.1 or 7+): copies src\ to ~\.aish and dot-sources it from $PROFILE.
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$dest = if ($env:AISH_INSTALL_DIR) { $env:AISH_INSTALL_DIR } else { Join-Path $HOME '.aish' }

New-Item -ItemType Directory -Path $dest -Force | Out-Null
Copy-Item (Join-Path $here 'src\aish.ps1') $dest -Force

$line = ". `"$(Join-Path $dest 'aish.ps1')`""
$profileDir = Split-Path -Parent $PROFILE
if (-not (Test-Path $profileDir)) { New-Item -ItemType Directory -Path $profileDir -Force | Out-Null }
if (-not (Test-Path $PROFILE)) { New-Item -ItemType File -Path $PROFILE -Force | Out-Null }
if (Select-String -Path $PROFILE -SimpleMatch 'aish.ps1' -Quiet) {
    Write-Host "already configured: $PROFILE"
} else {
    Add-Content -Path $PROFILE -Value "`n# aish: natural language to shell command (Ctrl+g)`n$line"
    Write-Host "added to $PROFILE"
}
Write-Host "Installed to $dest. Open a new PowerShell window, then run: aish login"
