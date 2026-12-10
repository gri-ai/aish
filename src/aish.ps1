# aish.ps1 - natural language to shell command (Windows PowerShell 5.1 and PowerShell 7+).
# Dot-source from your $PROFILE:   . "$HOME\.aish\aish.ps1"
#
#   aish login            sign in (OAuth + PKCE, opens your browser)
#   aish logout           forget the stored token
#   aish "<description>"  print a command and add it to history (press Up to use it)
#   aish update           download the latest version and reinstall in place
#   aish uninstall        remove aish, its login data and its $PROFILE line (-y: no prompt)
#   Ctrl+g                replace the current prompt line with the suggested command
#
# Environment: AISH_TARGET_OS (macos|linux|windows), AISH_MCP_URL, AISH_REF, AISH_KEY (default Ctrl+g)
# Each query is a paid call (about $0.01).

$script:AishVersion = '0.2.2'
$script:AishMcpUrl = if ($env:AISH_MCP_URL) { $env:AISH_MCP_URL } else { 'https://platform.status402.io/mcp/paid/veryliz/scope/dev/gozcu/search_command' }
$script:AishPort = 53682
$script:AishRedirect = "http://127.0.0.1:$($script:AishPort)/callback"
$script:AishAuthBase = if ($script:AishMcpUrl -match '^(https?://[^/]+)') { $Matches[1] } else { 'https://platform.status402.io' }

# Custom exception text carrying an exit-code-like hint (2 = login needed, 3 = payment)
function script:New-AishError([string]$Message, [int]$Code = 1) {
    $ex = New-Object System.Exception($Message)
    $ex.Data['AishCode'] = $Code
    return $ex
}

function script:Test-AishWindows {
    # $IsWindows does not exist on Windows PowerShell 5.1 (which is always Windows)
    if (Test-Path variable:IsWindows) { return [bool]$IsWindows }
    return $true
}

function script:Get-AishConfigDir {
    if (Test-AishWindows) {
        $base = if ($env:APPDATA) { $env:APPDATA } else { Join-Path $HOME 'AppData\Roaming' }
        return (Join-Path $base 'aish')
    }
    $xdg = if ($env:XDG_CONFIG_HOME) { $env:XDG_CONFIG_HOME } else { Join-Path $HOME '.config' }
    return (Join-Path $xdg 'aish')
}

function script:Get-AishTargetOs {
    if ($env:AISH_TARGET_OS) { return $env:AISH_TARGET_OS.ToLowerInvariant() }
    if ((Test-Path variable:IsMacOS) -and $IsMacOS) { return 'macos' }
    if ((Test-Path variable:IsLinux) -and $IsLinux) { return 'linux' }
    return 'windows'
}

function script:Write-AishPrivate([string]$Path, [string]$Content) {
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        if (-not (Test-AishWindows)) { & chmod 700 $dir 2>$null }
    }
    [System.IO.File]::WriteAllText($Path, $Content, (New-Object System.Text.UTF8Encoding($false)))
    if (-not (Test-AishWindows)) { & chmod 600 $Path 2>$null }
}

function script:Read-AishFile([string]$Name) {
    $p = Join-Path (Get-AishConfigDir) $Name
    if (Test-Path $p) { return [System.IO.File]::ReadAllText($p) }
    return $null
}

# Returns @{ Status; Content; Headers }; never throws for HTTP error statuses.
function script:Invoke-AishHttp {
    param(
        [string]$Uri,
        [string]$Method = 'POST',
        [hashtable]$Headers = @{},
        $Body = $null,
        [string]$ContentType = $null
    )
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    } catch { }
    $ProgressPreference = 'SilentlyContinue' # local: hide Invoke-WebRequest's own progress
    $params = @{ Uri = $Uri; Method = $Method; Headers = $Headers; UseBasicParsing = $true; ErrorAction = 'Stop'; TimeoutSec = 90 }
    if ($null -ne $Body) { $params.Body = $Body }
    if ($ContentType) { $params.ContentType = $ContentType }
    try {
        $r = Invoke-WebRequest @params
        $content = $r.Content
        if ($content -is [byte[]]) { $content = [System.Text.Encoding]::UTF8.GetString($content) }
        return @{ Status = [int]$r.StatusCode; Content = [string]$content; Headers = $r.Headers }
    } catch {
        $resp = $_.Exception.Response
        if ($null -eq $resp) { throw (New-AishError "network error: $($_.Exception.Message)") }
        $content = $null
        if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $content = $_.ErrorDetails.Message }
        if (-not $content -and $resp -is [System.Net.HttpWebResponse]) {
            try {
                $sr = New-Object System.IO.StreamReader($resp.GetResponseStream())
                $content = $sr.ReadToEnd()
                $sr.Dispose()
            } catch { }
        }
        return @{ Status = [int]$resp.StatusCode; Content = [string]$content; Headers = $resp.Headers }
    }
}

function script:ConvertTo-AishBase64Url([byte[]]$Bytes) {
    return [Convert]::ToBase64String($Bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function script:Get-AishQueryParam([string]$Query, [string]$Key) {
    foreach ($kv in $Query.Split('&')) {
        $i = $kv.IndexOf('=')
        if ($i -lt 0) { continue }
        if ($kv.Substring(0, $i) -eq $Key) {
            return [Uri]::UnescapeDataString($kv.Substring($i + 1).Replace('+', ' '))
        }
    }
    return ''
}

function script:Open-AishBrowser([string]$Url) {
    try {
        if (Test-AishWindows) { Start-Process $Url }
        elseif ((Test-Path variable:IsMacOS) -and $IsMacOS) { & open $Url }
        else { & xdg-open $Url }
    } catch { }
}

function script:Get-AishCallbackQuery([string]$Url) {
    $listener = $null
    try {
        $listener = New-Object System.Net.HttpListener
        $listener.Prefixes.Add("http://127.0.0.1:$($script:AishPort)/")
        $listener.Start()
    } catch {
        $listener = $null
    }
    [Console]::Error.WriteLine("Opening your browser to sign in. If it does not open, visit:`n$Url")
    Open-AishBrowser $Url
    if ($null -eq $listener) {
        [Console]::Error.WriteLine("After approving, your browser is sent to a http://127.0.0.1:$($script:AishPort)/... address that may fail to load.")
        $pasted = Read-Host 'Paste that full URL here'
        $i = $pasted.IndexOf('?')
        if ($i -lt 0) { throw (New-AishError 'that URL has no query string') }
        return $pasted.Substring($i + 1)
    }
    try {
        [Console]::Error.WriteLine('Waiting for the browser (up to 3 minutes)...')
        $deadline = [DateTime]::UtcNow.AddMinutes(3)
        while ([DateTime]::UtcNow -lt $deadline) {
            $async = $listener.BeginGetContext($null, $null)
            if (-not $async.AsyncWaitHandle.WaitOne(1000)) { continue }
            $ctx = $listener.EndGetContext($async)
            if ($ctx.Request.Url.AbsolutePath -ne '/callback') {
                $ctx.Response.StatusCode = 404
                $ctx.Response.Close()
                continue
            }
            $html = [System.Text.Encoding]::UTF8.GetBytes('<html><body style="font-family:sans-serif"><h3>aish: login complete.</h3><p>You can close this tab.</p></body></html>')
            $ctx.Response.ContentType = 'text/html; charset=utf-8'
            $ctx.Response.ContentLength64 = $html.Length
            $ctx.Response.OutputStream.Write($html, 0, $html.Length)
            $ctx.Response.Close()
            return $ctx.Request.Url.Query.TrimStart('?')
        }
        throw (New-AishError 'timed out waiting for the login callback')
    } finally {
        $listener.Stop()
        $listener.Close()
    }
}

function script:Invoke-AishLogin {
    $dir = Get-AishConfigDir
    $clientJson = Read-AishFile 'client.json'
    $clientId = $null
    if ($clientJson) {
        try {
            $c = $clientJson | ConvertFrom-Json
            if ($c.redirect_uri -eq $script:AishRedirect) { $clientId = $c.client_id }
        } catch { }
    }
    if (-not $clientId) {
        $reg = @{
            client_name                = 'aish'
            redirect_uris              = @($script:AishRedirect)
            grant_types                = @('authorization_code')
            response_types             = @('code')
            token_endpoint_auth_method = 'none'
        } | ConvertTo-Json -Compress
        $r = Invoke-AishHttp -Uri "$($script:AishAuthBase)/api/v1/oauth/register" -Headers @{ Accept = 'application/json' } `
            -Body ([System.Text.Encoding]::UTF8.GetBytes($reg)) -ContentType 'application/json'
        if ($r.Status -lt 200 -or $r.Status -ge 300) { throw (New-AishError "client registration failed (HTTP $($r.Status)): $($r.Content)") }
        $clientId = ($r.Content | ConvertFrom-Json).client_id
        if (-not $clientId) { throw (New-AishError 'client registration returned no client_id') }
        Write-AishPrivate (Join-Path $dir 'client.json') (@{ client_id = $clientId; redirect_uri = $script:AishRedirect } | ConvertTo-Json -Compress)
    }

    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $vb = New-Object byte[] 32
    $rng.GetBytes($vb)
    $verifier = ConvertTo-AishBase64Url $vb
    $sb = New-Object byte[] 16
    $rng.GetBytes($sb)
    $state = ConvertTo-AishBase64Url $sb
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $challenge = ConvertTo-AishBase64Url ($sha.ComputeHash([System.Text.Encoding]::ASCII.GetBytes($verifier)))

    $esc = { param($s) [Uri]::EscapeDataString($s) }
    $url = "$($script:AishAuthBase)/oauth/authorize?response_type=code&client_id=$(& $esc $clientId)&redirect_uri=$(& $esc $script:AishRedirect)" +
    "&code_challenge=$challenge&code_challenge_method=S256&state=$state&resource=$(& $esc $script:AishMcpUrl)"

    $qs = Get-AishCallbackQuery $url
    $err = Get-AishQueryParam $qs 'error'
    if ($err) { throw (New-AishError "authorization failed: $err $(Get-AishQueryParam $qs 'error_description')") }
    if ((Get-AishQueryParam $qs 'state') -ne $state) { throw (New-AishError 'state mismatch in the callback; login aborted') }
    $code = Get-AishQueryParam $qs 'code'
    if (-not $code) { throw (New-AishError 'no authorization code in the callback') }

    $form = @{
        grant_type    = 'authorization_code'
        code          = $code
        redirect_uri  = $script:AishRedirect
        client_id     = $clientId
        code_verifier = $verifier
        resource      = $script:AishMcpUrl
    }
    $r = Invoke-AishHttp -Uri "$($script:AishAuthBase)/api/v1/oauth/token" -Headers @{ Accept = 'application/json' } `
        -Body $form -ContentType 'application/x-www-form-urlencoded'
    if ($r.Status -lt 200 -or $r.Status -ge 300) { throw (New-AishError "token exchange failed (HTTP $($r.Status)): $($r.Content)") }
    $tok = $r.Content | ConvertFrom-Json
    if (-not $tok.access_token) { throw (New-AishError 'token response had no access_token') }
    $exp = 0
    if ($tok.expires_in -and [int64]$tok.expires_in -gt 0) {
        $exp = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + [int64]$tok.expires_in
    }
    Write-AishPrivate (Join-Path $dir 'token.json') (@{ access_token = $tok.access_token; expires_at = $exp } | ConvertTo-Json -Compress)
    $toolPath = Join-Path $dir 'tool_name'
    if (Test-Path $toolPath) { Remove-Item $toolPath -Force }
    [Console]::Error.WriteLine('aish: logged in.')
}

function script:Invoke-AishLogout {
    $dir = Get-AishConfigDir
    foreach ($n in 'token.json', 'tool_name') {
        $p = Join-Path $dir $n
        if (Test-Path $p) { Remove-Item $p -Force }
    }
    [Console]::Error.WriteLine('aish: logged out.')
}

function script:Get-AishRpcJson($Resp) {
    $b = ([string]$Resp.Content).Trim()
    if (-not $b) { return $null }
    if ($b.StartsWith('{') -or $b.StartsWith('[')) { return ($b | ConvertFrom-Json) }
    $last = $null
    foreach ($line in ($b -split "`r?`n")) {
        if ($line.StartsWith('data:')) { $last = $line.Substring(5).TrimStart() }
    }
    if ($null -eq $last) { return $null }
    return ($last | ConvertFrom-Json)
}

function script:Test-AishHttp($Resp) {
    if ($Resp.Status -ge 200 -and $Resp.Status -lt 300) { return }
    if ($Resp.Status -eq 401) { throw (New-AishError 'not logged in or the token expired. Run: aish login' 2) }
    if ($Resp.Status -eq 402) {
        $m = ''
        try { $j = Get-AishRpcJson $Resp; if ($j.error.message) { $m = ": $($j.error.message)" } elseif ($j.message) { $m = ": $($j.message)" } } catch { }
        throw (New-AishError "payment required$m" 3)
    }
    $snippet = [string]$Resp.Content
    if ($snippet.Length -gt 300) { $snippet = $snippet.Substring(0, 300) }
    throw (New-AishError "MCP server returned HTTP $($Resp.Status): $snippet")
}

function script:Test-AishRpc($Json) {
    if ($null -eq $Json) { throw (New-AishError 'empty response from the MCP server') }
    if ($Json.PSObject.Properties.Name -contains 'error') {
        throw (New-AishError "MCP error: $($Json.error.message)")
    }
}

function script:Send-AishMcp([hashtable]$Headers, [hashtable]$Message) {
    $json = $Message | ConvertTo-Json -Depth 10 -Compress
    $r = Invoke-AishHttp -Uri $script:AishMcpUrl -Headers $Headers -Body ([System.Text.Encoding]::UTF8.GetBytes($json)) -ContentType 'application/json'
    Test-AishHttp $r
    return $r
}

function script:Format-AishCommand([string]$Text) {
    $lines = @($Text -split "`r?`n" | Where-Object { $_ -notmatch '^\s*```' })
    while ($lines.Count -gt 0 -and $lines[0].Trim() -eq '') { $lines = $lines[1..($lines.Count - 1)] }
    while ($lines.Count -gt 0 -and $lines[-1].Trim() -eq '') { $lines = $lines[0..($lines.Count - 2)] }
    if ($lines.Count -eq 1 -and $lines[0] -match '^`[^`].*`$') { $lines[0] = $lines[0].Substring(1, $lines[0].Length - 2) }
    if ($lines.Count -eq 1 -and $lines[0].Trim() -match '^".*"$') { $lines[0] = $lines[0].Trim(); $lines[0] = $lines[0].Substring(1, $lines[0].Length - 2) }
    return (($lines -join "`n").Trim())
}

# Progress bar (Write-Progress). AISH_PROGRESS=0 turns it off.
function script:Write-AishProgress([string]$Status, [int]$Percent) {
    if ($env:AISH_PROGRESS -eq '0') { return }
    Write-Progress -Id 4021 -Activity 'aish' -Status $Status -PercentComplete $Percent
}

# Returns the command string; throws on failure.
function script:Invoke-AishQuery([string]$Query) {
    try {
        return (Invoke-AishQueryCore $Query)
    } finally {
        if ($env:AISH_PROGRESS -ne '0') { Write-Progress -Id 4021 -Activity 'aish' -Completed }
    }
}

function script:Invoke-AishQueryCore([string]$Query) {
    if (-not $Query.Trim()) { throw (New-AishError 'empty query') }
    $dir = Get-AishConfigDir
    $tokenText = Read-AishFile 'token.json'
    if (-not $tokenText) { throw (New-AishError 'not logged in. Run: aish login' 2) }
    $tok = $null
    try { $tok = $tokenText | ConvertFrom-Json } catch { }
    if (-not $tok -or -not $tok.access_token) { throw (New-AishError 'stored token is unreadable. Run: aish login' 2) }
    if ($tok.expires_at -and [int64]$tok.expires_at -gt 0 -and [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() -ge ([int64]$tok.expires_at - 30)) {
        throw (New-AishError 'the token expired. Run: aish login' 2)
    }
    $os = Get-AishTargetOs
    $headers = @{
        Authorization = "Bearer $($tok.access_token)"
        Accept        = 'application/json, text/event-stream'
    }

    Write-AishProgress 'Connecting...' 10
    $r = Send-AishMcp $headers @{
        jsonrpc = '2.0'; id = 1; method = 'initialize'
        params  = @{ protocolVersion = '2025-03-26'; capabilities = @{}; clientInfo = @{ name = 'aish'; version = $script:AishVersion } }
    }
    Test-AishRpc (Get-AishRpcJson $r)
    $sid = $null
    foreach ($k in $r.Headers.Keys) {
        if ($k -ieq 'Mcp-Session-Id') { $sid = @($r.Headers[$k])[0] }
    }
    if ($sid) { $headers['Mcp-Session-Id'] = [string]$sid }

    [void](Send-AishMcp $headers @{ jsonrpc = '2.0'; method = 'notifications/initialized' })

    $tool = $null
    $toolPath = Join-Path $dir 'tool_name'
    if (Test-Path $toolPath) { $tool = ([System.IO.File]::ReadAllText($toolPath)).Trim() }
    if (-not $tool) {
        Write-AishProgress 'Finding the tool...' 35
        $r = Send-AishMcp $headers @{ jsonrpc = '2.0'; id = 2; method = 'tools/list' }
        $j = Get-AishRpcJson $r
        Test-AishRpc $j
        $match = @($j.result.tools | Where-Object { $_.name -like '*search_command' } | Select-Object -First 1)
        if ($match.Count -eq 0 -or -not $match[0]) { throw (New-AishError "no tool ending in 'search_command' found on the MCP server") }
        $tool = $match[0].name
        Write-AishPrivate $toolPath $tool
    }

    Write-AishProgress 'Generating the command...' 60
    $r = Send-AishMcp $headers @{
        jsonrpc = '2.0'; id = 3; method = 'tools/call'
        params  = @{ name = $tool; arguments = @{ query = $Query; target_os = $os } }
    }
    $j = Get-AishRpcJson $r
    if ($null -ne $j -and ($j.PSObject.Properties.Name -contains 'error')) {
        if (Test-Path $toolPath) { Remove-Item $toolPath -Force }
    }
    Test-AishRpc $j
    $parts = @()
    foreach ($c in @($j.result.content)) {
        if ($c -and $c.type -eq 'text') { $parts += [string]$c.text }
    }
    $text = $parts -join "`n"
    if ($j.result.isError -eq $true) { throw (New-AishError "tool error: $text") }
    try {
        # The tool may return a JSON-encoded string ("ls -la") or an object {"command": "..."}: decode either
        $o = $text | ConvertFrom-Json -ErrorAction Stop
        if ($o -is [string]) { $text = $o }
        elseif ($o -is [psobject] -and $o.command) { $text = [string]$o.command }
    } catch { }
    $cmd = Format-AishCommand $text
    if (-not $cmd) { throw (New-AishError 'the tool returned no command') }
    return $cmd
}

function script:Invoke-AishUpdate {
    $dest = $PSScriptRoot
    if ((Test-Path (Join-Path $dest '..\.git')) -and (Test-Path (Join-Path $dest '..\install.ps1'))) { throw (New-AishError "running from a git checkout ($dest); use git pull") }
    $ref = if ($env:AISH_REF) { $env:AISH_REF } else { 'main' }
    $old = $script:AishVersion
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("aish-update-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    $prevDir = $env:AISH_INSTALL_DIR
    try {
        $installer = Join-Path $tmp 'install.ps1'
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -UseBasicParsing -Uri "https://raw.githubusercontent.com/gri-ai/aish-dist/$ref/install.ps1" -OutFile $installer
        $env:AISH_INSTALL_DIR = $dest
        & $installer
    } finally {
        $env:AISH_INSTALL_DIR = $prevDir
        Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    }
    . (Join-Path $dest 'aish.ps1')
    $new = $script:AishVersion
    if ($new -eq $old) { Write-Host "aish already up to date ($old)" } else { Write-Host "aish updated: $old -> $new" }
}

function script:Invoke-AishUninstall([string]$Flag) {
    $dest = $PSScriptRoot
    if ((Test-Path (Join-Path $dest '..\.git')) -and (Test-Path (Join-Path $dest '..\install.ps1'))) { throw (New-AishError "running from a git checkout ($dest); nothing to uninstall") }
    $configDir = Get-AishConfigDir
    if ($Flag -notmatch '^(-y|--yes)$') {
        $ans = Read-Host "Remove aish from $dest, its login data in $configDir, and its line in your `$PROFILE? [y/N]"
        if ($ans -notmatch '^(y|yes)$') { Write-Host 'aborted'; return }
    }
    if ((Test-Path $PROFILE) -and (Select-String -Path $PROFILE -SimpleMatch 'aish.ps1' -Quiet)) {
        Copy-Item $PROFILE "$PROFILE.aish.bak" -Force
        $kept = @(Get-Content $PROFILE | Where-Object { $_ -notmatch 'aish\.ps1|^# aish: natural language' })
        Set-Content -Path $PROFILE -Value $kept
        Write-Host "removed the aish lines from $PROFILE (backup: $PROFILE.aish.bak)"
    }
    if (Test-Path $configDir) { Remove-Item -Recurse -Force $configDir; Write-Host "removed $configDir" }
    # only delete files the installer created, then the directory if it is empty
    foreach ($f in 'aish.ps1', 'aish.sh', 'aish.plugin.sh') { Remove-Item -Force (Join-Path $dest $f) -ErrorAction SilentlyContinue }
    if (-not (Get-ChildItem -Force $dest -ErrorAction SilentlyContinue)) { Remove-Item -Force $dest -ErrorAction SilentlyContinue; Write-Host "removed $dest" }
    # unload from this session too
    if ($script:AishKey) { try { Remove-PSReadLineKeyHandler -Chord $script:AishKey } catch { } }
    Remove-Item Function:\aish -ErrorAction SilentlyContinue
    Write-Host 'aish uninstalled.'
}

function aish {
    $first = if ($args.Count -gt 0) { [string]$args[0] } else { '' }
    try {
        switch -Regex ($first) {
            '^login$' { Invoke-AishLogin; return }
            '^logout$' { Invoke-AishLogout; return }
            '^update$' { Invoke-AishUpdate; return }
            '^uninstall$' { Invoke-AishUninstall $(if ($args.Count -gt 1) { [string]$args[1] } else { '' }); return }
            '^(help|-h|--help)$|^$' {
                Write-Host 'aish login | aish logout | aish update | aish uninstall | aish "<description>"  (Ctrl+g on the prompt line replaces it with a command)'
                return
            }
            '^(version|--version)$' { Write-Host "aish $($script:AishVersion)"; return }
        }
        $rest = if ($first -eq 'query') { @($args | Select-Object -Skip 1) } else { @($args) }
        $cmd = Invoke-AishQuery (($rest | ForEach-Object { [string]$_ }) -join ' ')
        Write-Output $cmd
        try { [Microsoft.PowerShell.PSConsoleReadLine]::AddToHistory($cmd) } catch { }
    } catch {
        $code = 1
        if ($_.Exception.Data -and $_.Exception.Data.Contains('AishCode')) { $code = $_.Exception.Data['AishCode'] }
        [Console]::Error.WriteLine("aish: $($_.Exception.Message)")
        $global:LASTEXITCODE = $code
    }
}

# PSReadLine key handler (interactive hosts only)
if (Get-Module -Name PSReadLine) {
    $script:AishKey = if ($env:AISH_KEY) { $env:AISH_KEY } else { 'Ctrl+g' }
    Set-PSReadLineKeyHandler -Chord $script:AishKey -BriefDescription 'AishSuggest' -LongDescription 'Replace the line with a command suggested by aish' -ScriptBlock {
        $line = $null
        $cursor = $null
        [Microsoft.PowerShell.PSConsoleReadLine]::GetBufferState([ref]$line, [ref]$cursor)
        if (-not $line -or -not $line.Trim()) { return }
        try {
            $cmd = Invoke-AishQuery $line
            [Microsoft.PowerShell.PSConsoleReadLine]::Replace(0, $line.Length, $cmd)
        } catch {
            Write-Host ''
            Write-Host "aish: $($_.Exception.Message)" -ForegroundColor Red
            try { [Microsoft.PowerShell.PSConsoleReadLine]::InvokePrompt() } catch { }
        }
    }
}
