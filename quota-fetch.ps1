# Fetches live account-wide plan limits and writes them to quota.json, run hidden by session-lights.ps1.
#   Claude: Anthropic OAuth usage endpoint, once an hour, or now with -Claude (the widget passes it when its Claude row is clicked).
#   Codex:  the local Codex app-server (the rollout logs only update when a Codex turn ends).
param([switch]$Claude)
$ErrorActionPreference = 'Stop'
# One worker at a time: a leftover one from a restarted widget would otherwise write back an older snapshot.
$lock = New-Object System.Threading.Mutex($false, 'Local\SessionLightsQuotaFetch')
# Wait for a running worker (a click run is short) rather than dropping this round.
try { if (-not $lock.WaitOne($(if ($Claude) { 45000 } else { 15000 }))) { exit 0 } } catch [System.Threading.AbandonedMutexException] {}
$out = Join-Path $PSScriptRoot 'quota.json'
$now = [DateTimeOffset]::Now.ToUnixTimeSeconds()
$data = [ordered]@{ claude = $null; claudeTried = 0; claudeWaitUntil = 0; claudeError = $null; codex = $null }
# Keep the last good value of a source whose fetch fails or is skipped this round.
if (Test-Path $out) { try { $old = Get-Content $out -Raw -Encoding UTF8 | ConvertFrom-Json; $data.claude = $old.claude; $data.claudeTried = [long]$old.claudeTried; $data.claudeWaitUntil = [long]$old.claudeWaitUntil; $data.claudeError = $old.claudeError; $data.codex = $old.codex } catch {} }
function Save-Quota {
    $tmp = "$out.$PID.tmp"   # per-process, so a leftover worker from a restarted widget never shares it
    $data | ConvertTo-Json -Depth 4 | Set-Content $tmp -Encoding UTF8
    Move-Item $tmp $out -Force
}

# Claude: Anthropic's OAuth usage endpoint, at most once an hour on its own (polling every 5 minutes hit a 429)
# or on a click, and never while a 429 Retry-After is pending. A failed try also waits the hour (VPN down).
$claudeGap = if ($Claude) { 20 } else { 3600 }
$claudeDue = ($now -ge $data.claudeWaitUntil) -and (($now - $data.claudeTried) -ge $claudeGap)
if ($claudeDue) {
    $data.claudeTried = $now
    $data.claudeError = $null
    try { Save-Quota } catch {}   # saved first, so the next worker keeps the interval even when this call fails
    try {
        $credFile = Join-Path $env:USERPROFILE '.claude\.credentials.json'
        if (-not (Test-Path $credFile)) { $data.claudeError = 'login'; throw 'not logged in' }
        $cred = Get-Content $credFile -Raw -Encoding UTF8 | ConvertFrom-Json
        # The CLI login expires on its own (loginEnded = time_limit) and leaves an empty token: nothing to send.
        if (-not $cred.claudeAiOauth.accessToken) { $data.claudeError = 'login'; throw 'no token' }
        $h = @{ Authorization = "Bearer $($cred.claudeAiOauth.accessToken)"; 'anthropic-beta' = 'oauth-2025-04-20' }
        $u = Invoke-RestMethod -Uri 'https://api.anthropic.com/api/oauth/usage' -Headers $h -TimeoutSec 10
        # An explicit $null: a block that outputs nothing is serialized as {} and breaks the widget's read.
        $unix = { param($iso) if ($iso) { [DateTimeOffset]::Parse($iso, [Globalization.CultureInfo]::InvariantCulture).ToUnixTimeSeconds() } else { $null } }
        # Only the weekly figure is shown, so a reply without it keeps the last good snapshot.
        if ($null -ne $u.seven_day.utilization) {
            $data.claude = [ordered]@{
                at = $now
                fh = $u.five_hour.utilization; fhReset = & $unix $u.five_hour.resets_at
                sd = $u.seven_day.utilization; sdReset = & $unix $u.seven_day.resets_at
            }
        }
    } catch {
        $resp = $_.Exception.Response
        if ($resp -and [int]$resp.StatusCode -eq 401) { $data.claudeError = 'login' }
        if ($resp -and [int]$resp.StatusCode -eq 429) {
            $wait = 0; [void][int]::TryParse([string]$resp.Headers['Retry-After'], [ref]$wait)
            # Counted from the response, not the request, so a slow reply does not shorten the wait.
            $data.claudeWaitUntil = [DateTimeOffset]::Now.ToUnixTimeSeconds() + [math]::Max($wait, 600)
        }
    }
}
# A click run fetches Claude only: it never holds the lock through a Codex query the timer will do anyway.
if ($Claude) { Save-Quota; exit 0 }

$cmd = (Get-Command codex.cmd, codex.exe -ErrorAction SilentlyContinue | Select-Object -First 1).Source
if ($cmd) {
    $psi = New-Object Diagnostics.ProcessStartInfo
    if ($cmd -like '*.exe') { $psi.FileName = $cmd; $psi.Arguments = 'app-server' }
    else { $psi.FileName = $env:ComSpec; $psi.Arguments = "/d /s /c `"`"$cmd`" app-server`"" }   # /s + outer quotes survive spaces and parentheses
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $p = $null
    try {
        $p = [Diagnostics.Process]::Start($psi)
        $p.BeginErrorReadLine()   # drain stderr so the server never blocks on it
        $p.StandardInput.WriteLine('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"session-lights","version":"1.0"}}}')
        $p.StandardInput.WriteLine('{"jsonrpc":"2.0","method":"initialized"}')
        $p.StandardInput.WriteLine('{"jsonrpc":"2.0","id":2,"method":"account/rateLimits/read"}')
        $p.StandardInput.Flush()
        $deadline = [DateTime]::Now.AddSeconds(30)
        while ([DateTime]::Now -lt $deadline) {
            $task = $p.StandardOutput.ReadLineAsync()
            if (-not $task.Wait([math]::Max(1, ($deadline - [DateTime]::Now).TotalMilliseconds))) { break }
            $line = $task.Result
            if ($null -eq $line) { break }
            if ($line -notmatch '"id"\s*:\s*2\b') { continue }
            $rl = ($line | ConvertFrom-Json).result.rateLimits
            if ($rl) {
                $data.codex = [ordered]@{
                    at = $now
                    fh = $rl.primary.usedPercent; fhReset = $rl.primary.resetsAt
                    sd = $rl.secondary.usedPercent; sdReset = $rl.secondary.resetsAt
                }
            }
            break
        }
    } catch {
    } finally {
        # cmd.exe / codex.exe may spawn children; kill the whole tree.
        if ($p) { try { & taskkill.exe /T /F /PID $p.Id 2>$null | Out-Null } catch {} }
    }
}

Save-Quota
