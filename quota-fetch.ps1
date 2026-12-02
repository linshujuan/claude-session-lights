# Fetches live account-wide plan limits and writes them to quota.json, run hidden by session-lights.ps1.
#   Claude: Anthropic OAuth usage endpoint (only while the desktop app runs, every ~5 min).
#   Codex:  the local Codex app-server (the rollout logs only update when a Codex turn ends).
$ErrorActionPreference = 'Stop'
# One worker at a time: a leftover one from a restarted widget would otherwise write back an older snapshot.
$lock = New-Object System.Threading.Mutex($false, 'Local\SessionLightsQuotaFetch')
try { if (-not $lock.WaitOne(0)) { exit 0 } } catch [System.Threading.AbandonedMutexException] {}
$out = Join-Path $PSScriptRoot 'quota.json'
$now = [DateTimeOffset]::Now.ToUnixTimeSeconds()
$data = [ordered]@{ claude = $null; claudeTried = 0; codex = $null }
# Keep the last good value of a source whose fetch fails or is skipped this round.
if (Test-Path $out) { try { $old = Get-Content $out -Raw -Encoding UTF8 | ConvertFrom-Json; $data.claude = $old.claude; $data.claudeTried = [long]$old.claudeTried; $data.codex = $old.codex } catch {} }
function Save-Quota {
    $tmp = "$out.$PID.tmp"   # per-process, so a leftover worker from a restarted widget never shares it
    $data | ConvertTo-Json -Depth 4 | Set-Content $tmp -Encoding UTF8
    Move-Item $tmp $out -Force
}

# Claude: Anthropic's OAuth usage endpoint, only while the Claude desktop app runs (the network/VPN is
# up then) and at most every ~5 minutes; any failure just keeps the last value.
$claudeApp = Get-Process -Name claude -ErrorAction SilentlyContinue | Where-Object { $_.Path -like '*\app\Claude.exe' } | Select-Object -First 1
# Throttled on the last attempt, not the last success, so a failing call is not retried every run.
$claudeDue = ($now - $data.claudeTried) -ge 270
if ($claudeApp -and $claudeDue) {
    $data.claudeTried = $now
    try { Save-Quota } catch {}   # saved first, so the next worker keeps the interval even when this call fails
    try {
        $cred = Get-Content (Join-Path $env:USERPROFILE '.claude\.credentials.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $h = @{ Authorization = "Bearer $($cred.claudeAiOauth.accessToken)"; 'anthropic-beta' = 'oauth-2025-04-20' }
        $u = Invoke-RestMethod -Uri 'https://api.anthropic.com/api/oauth/usage' -Headers $h -TimeoutSec 10
        $unix = { param($iso) if ($iso) { [DateTimeOffset]::Parse($iso, [Globalization.CultureInfo]::InvariantCulture).ToUnixTimeSeconds() } }
        # Each window on its own: one missing (no active 5h window, say) must not discard the other.
        if ($u.five_hour -or $u.seven_day) {
            $data.claude = [ordered]@{
                at = $now
                fh = $u.five_hour.utilization; fhReset = & $unix $u.five_hour.resets_at
                sd = $u.seven_day.utilization; sdReset = & $unix $u.seven_day.resets_at
            }
        }
    } catch {}
}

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
