# Install aish for PowerShell (5.1 or 7+): copies src\ to ~\.aish and dot-sources it from $PROFILE.
$ErrorActionPreference = 'Stop'
$here = if ($MyInvocation.MyCommand.Path) { Split-Path -Parent $MyInvocation.MyCommand.Path } else { '' }
$dest = if ($env:AISH_INSTALL_DIR) { $env:AISH_INSTALL_DIR } else { Join-Path $HOME '.aish' }

if (-not $here -or -not (Test-Path (Join-Path $here 'src\aish.ps1'))) {
    # run via `irm ... | iex` (or without src\): download the repo from GitHub
    $ref = if ($env:AISH_REF) { $env:AISH_REF } else { 'main' }
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("aish-install-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    try {
        $zip = Join-Path $tmp 'aish.zip'
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -UseBasicParsing -Uri "https://codeload.github.com/veryliz/aish/zip/refs/heads/$ref" -OutFile $zip
        Expand-Archive -Path $zip -DestinationPath $tmp -Force
        $here = (Get-ChildItem -Path $tmp -Directory | Select-Object -First 1).FullName
        if (-not (Test-Path (Join-Path $here 'src\aish.ps1'))) { throw "install: src\aish.ps1 not found in the downloaded archive" }
        New-Item -ItemType Directory -Path $dest -Force | Out-Null
        Copy-Item (Join-Path $here 'src\aish.ps1') $dest -Force
    } finally {
        Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    }
} else {
    New-Item -ItemType Directory -Path $dest -Force | Out-Null
    Copy-Item (Join-Path $here 'src\aish.ps1') $dest -Force
}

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
