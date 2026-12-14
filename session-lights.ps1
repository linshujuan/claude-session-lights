# Floating always-on-top status lights, one per running Claude Code session.
# Source: ~/.claude/sessions/<pid>.json, written by Claude Code itself (status: busy | waiting | idle).
param(
    [switch]$Probe,         # print each session's resolved state and exit (no window)
    [string]$SessionsDir,   # read session files from another folder (testing with edited copies)
    [switch]$Stop,          # ask the running instance to quit cleanly (removes its tray icon)
    [switch]$Restart        # stop the running instance, then start this one
)
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

# A named event lets a new process ask the running one to quit cleanly. Killing the process
# instead leaves a dead tray icon behind until the mouse passes over it.
$quitEvent = New-Object System.Threading.EventWaitHandle($false, 'AutoReset', 'Local\ClaudeSessionLightsQuit')
if ($Stop -or $Restart) {
    [void]$quitEvent.Set()
    if ($Stop) { exit }
}

if (-not $Probe) {
    $created = $false
    $mutex = New-Object System.Threading.Mutex($false, 'Local\ClaudeSessionLights')
    # With -Restart, wait for the old instance to let go; otherwise a second copy just leaves.
    try { $created = $mutex.WaitOne($(if ($Restart) { 8000 } else { 0 })) } catch [System.Threading.AbandonedMutexException] { $created = $true }
    if (-not $created) { exit }
    [void]$quitEvent.Reset()   # a stale quit request must not close this new instance
}

$sessDir  = if ($SessionsDir) { $SessionsDir } else { Join-Path $env:USERPROFILE '.claude\sessions' }
$cfgPath  = Join-Path $PSScriptRoot 'settings.json'
$cfg = [pscustomobject]@{ left = 40; top = 40; hideNames = $false; compact = $false; collapseIdle = $false; sound = $true; hidden = $false; mainDir = $null; lang = 'auto' }
if (Test-Path $cfgPath) {
    try {
        $saved = Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in $saved.PSObject.Properties) { $cfg | Add-Member -Force -NotePropertyName $p.Name -NotePropertyValue $p.Value }
    } catch {}
}
# Sessions whose name is hidden one by one, keyed by the desktop's stable session id.
$cfg | Add-Member -Force -NotePropertyName hiddenSessions -NotePropertyValue @($(if ($cfg.PSObject.Properties['hiddenSessions']) { $cfg.hiddenSessions }) | Where-Object { $_ })
# Waiting rows dismissed by hand: session key -> the question it was waiting on when dismissed.
$cfg | Add-Member -Force -NotePropertyName dismissed -NotePropertyValue $(if ($cfg.PSObject.Properties['dismissed'] -and $cfg.dismissed) { $cfg.dismissed } else { [pscustomobject]@{} })
function Get-SessionKey($s) { if ($s.hostSessionId) { [string]$s.hostSessionId } else { [string]$s.sessionId } }
# Where a non-desktop session runs (desktop sessions, the usual case, get no label).
function Get-SessionSource($s) {
    $ep = if ($s.PSObject.Properties['entrypoint']) { [string]$s.entrypoint } else { '' }
    switch -Wildcard ($ep) { 'cli' { $UiText.srcCli } '*vscode*' { $UiText.srcVscode } 'claude-desktop' { $null } '' { $null } default { $ep } }
}
# Which wait a session is in: "statusUpdatedAt|questionId". A turn can ask twice without a status change,
# so the id counts too, but an id read only after the dismissal is the same wait, not a new one.
function Get-WaitMark($s) {
    $qid = if ($s.PSObject.Properties['questionId']) { [string]$s.questionId } else { '' }
    "$([string]$s.statusUpdatedAt)|$qid"
}
function Test-SameWait([string]$mark, $s) {
    $a = $mark -split '\|', 2; $b = (Get-WaitMark $s) -split '\|', 2
    # Two known ids decide alone: reopening a session restarts it with a new timestamp on the same question.
    if ($a[1] -and $b[1]) { $a[1] -eq $b[1] } else { $a[0] -eq $b[0] }
}
function Test-Dismissed($s) {
    $d = $cfg.dismissed.PSObject.Properties[(Get-SessionKey $s)]
    [bool]($d -and [string]$s.status -eq 'waiting' -and (Test-SameWait $d.Value $s))
}
function Test-NameHidden($s) { $cfg.hideNames -or ($cfg.hiddenSessions -contains (Get-SessionKey $s)) }
function Save-Cfg { try { $cfg | ConvertTo-Json | Set-Content $cfgPath -Encoding UTF8 } catch {} }

$strings = @{
    zh = @{
        busy = '运行中'; waiting = '等你处理'; idle = '空闲'; gone = '已中断'
        idleFold = '空闲 {0}'; idleFoldTip = '点一下折叠 / 展开空闲会话（刚跑完没看的不折叠）'
        toTray = '收进托盘'; eyeTip = '显示/隐藏会话名'; rowEyeTip = '只隐藏 / 显示这个会话名'
        noQuestionText = '（有问题等你回答）'; planPending = '计划等你批准'
        actEdit = '正在编辑 {0}'; actRead = '正在读 {0}'; actRun = '正在运行：{0}'; actSearch = '正在搜索 {0}'
        actAgent = '子代理：{0}'; actWeb = '正在查网页'; actMcp = '正在调用 {0}'; actOther = '正在用 {0}'
        waitReply = '你的回复'; waitAnswer = '回答问题'; waitPlan = '批准计划'; subagentsBg = '子代理在后台跑'
        noClaude = '没找到 Claude 窗口'; noUi = '没读到 Claude 的侧栏（收起了？），没有切换'
        dormantTip = 'Claude 回收了这个会话的空闲进程，点一下就恢复'; removeRow = '从面板移除这一行'; dismissTip = '先不显示（有新问题再出现）'
        workTip = '今天上班：{0}（开机、唤醒，或离开 3 小时后回来）'
        srcCli = '终端'; srcVscode = 'VS Code'; srcTip = '来源：{0}'
        notInSidebar = '侧栏里没找到这个会话'; ambiguous = '侧栏有同名会话，没有切换'; openFailed = '切换失败'
        sessionN = '会话 {0}'; askPrefix = '问：'; unreadTip = '刚跑完，还没看（点一下这行消掉）'
        goneTip = '运行中途消失了（崩溃或被关掉）'; subsTip = '子代理 {0} 个在跑'; empty = '没有运行中的会话'
        summary = 'Claude · 运行 {0} · 等你 {1} · 空闲 {2}'
        hideAll = '隐藏全部会话名'; compact = '只显示灯'; sound = '等你处理时提示音'; exit = '退出'
        showRowName = '显示这个会话名'; hideRowName = '隐藏这个会话名'; showWindow = '显示窗口'; hideNames = '隐藏会话名'
        quota5h = '5h'; quotaWeek = '周'; quotaUpdated = '更新于 {0}'; quotaBack = '{0} 后恢复'; quotaReset = '{0} 重置：{1}'
        quotaStale = '太久没更新，窗口已过期'; quotaClaudeSrc = '数据来自 Claude 桌面 App 的用量采样'
        quotaClick = '点这一行，更新 Claude 额度'; quotaFetching = '正在更新 Claude 额度…'; quotaLimited = 'Claude 额度接口限流中，{0} 后再点更新'; quotaJust = 'Claude 额度刚查过，20 秒后可再点'; quotaDone = 'Claude 额度已更新'; quotaFailed = 'Claude 额度更新失败（网络不通？），可再点重试'; quotaLogin = 'Claude Code 登录已过期：在终端运行 claude 重新登录后再点'
        quotaAt = '{0} 更新'; yesterday = '昨天'
    }
    en = @{
        busy = 'Working'; waiting = 'Waiting for you'; idle = 'Idle'; gone = 'Interrupted'
        idleFold = 'Idle {0}'; idleFoldTip = 'Click to collapse / expand idle sessions (unseen ones stay)'
        toTray = 'Hide to tray'; eyeTip = 'Show / hide session names'; rowEyeTip = 'Hide / show this session name only'
        noQuestionText = '(a question is waiting for you)'; planPending = 'A plan is waiting for approval'
        actEdit = 'Editing {0}'; actRead = 'Reading {0}'; actRun = 'Running: {0}'; actSearch = 'Searching {0}'
        actAgent = 'Subagent: {0}'; actWeb = 'Browsing the web'; actMcp = 'Calling {0}'; actOther = 'Using {0}'
        waitReply = 'your reply'; waitAnswer = 'an answer'; waitPlan = 'plan approval'; subagentsBg = 'Subagents working in the background'
        noClaude = 'Claude window not found'; noUi = "Couldn't read Claude's sidebar (collapsed?): not switching"
        dormantTip = 'Claude stopped this idle session; click to reopen it'; removeRow = 'Remove this row'; dismissTip = 'Hide for now (shows again on a new question)'
        workTip = 'Work started {0} (logon, wake, or back after 3h away)'
        srcCli = 'terminal'; srcVscode = 'VS Code'; srcTip = 'Source: {0}'
        notInSidebar = 'Session not found in the sidebar'; ambiguous = 'Several sidebar matches: not switching'; openFailed = 'Could not open the session'
        sessionN = 'Session {0}'; askPrefix = 'Q: '; unreadTip = 'Just finished, not seen yet (click the row to clear)'
        goneTip = 'Vanished while working (crashed or closed)'; subsTip = '{0} subagent(s) working'; empty = 'No running sessions'
        summary = 'Claude · working {0} · waiting {1} · idle {2}'
        hideAll = 'Hide all session names'; compact = 'Lights only'; sound = 'Chime when waiting'; exit = 'Exit'
        showRowName = 'Show this session name'; hideRowName = 'Hide this session name'; showWindow = 'Show window'; hideNames = 'Hide session names'
        quota5h = '5h'; quotaWeek = 'wk'; quotaUpdated = 'Updated {0}'; quotaBack = 'back in {0}'; quotaReset = '{0} resets: {1}'
        quotaStale = 'No recent sample; the window has expired'; quotaClaudeSrc = "From the Claude desktop app's usage samples"
        quotaClick = 'Click this row to update Claude usage'; quotaFetching = 'Updating Claude usage…'; quotaLimited = 'Claude usage is rate limited; click to update in {0}'; quotaJust = 'Claude usage was just checked; click again in 20s'; quotaDone = 'Claude usage updated'; quotaFailed = 'Could not update Claude usage (network down?); click to retry'; quotaLogin = 'Claude Code login expired: run claude in a terminal to sign in, then click again'
        quotaAt = 'updated {0}'; yesterday = 'yesterday'
    }
}
$lang = if ($cfg.lang -in 'zh', 'en') { $cfg.lang } elseif ([Globalization.CultureInfo]::CurrentUICulture.Name -like 'zh*') { 'zh' } else { 'en' }
$UiText = $strings[$lang]

$conv = New-Object System.Windows.Media.BrushConverter
function Get-Brush([string]$hex) { $conv.ConvertFromString($hex) }

$states = @{
    busy    = @{ color = '#3B82F6'; label = $UiText.busy }
    waiting = @{ color = '#F59E0B'; label = $UiText.waiting }
    idle    = @{ color = '#22C55E'; label = $UiText.idle }
    gone    = @{ color = '#6B7280'; label = $UiText.gone }
}

[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" SizeToContent="WidthAndHeight" ResizeMode="NoResize">
  <Border x:Name="Root" CornerRadius="10" Background="#E6181A20" BorderBrush="#33FFFFFF" BorderThickness="1" Padding="10,8">
    <StackPanel>
      <DockPanel x:Name="Header" Margin="0,0,0,4">
        <TextBlock x:Name="CloseBtn" DockPanel.Dock="Right" Text="&#xE8BB;" FontFamily="Segoe MDL2 Assets" Foreground="#99FFFFFF" FontSize="10" Margin="10,0,0,0" VerticalAlignment="Center" Cursor="Hand" Background="Transparent"/>
        <!-- Vector eye icon; the slash shows while names are hidden (Win10 icon font has no eye-off glyph). -->
        <Grid x:Name="EyeBtn" DockPanel.Dock="Right" Width="16" Height="16" Margin="10,0,0,0" VerticalAlignment="Center" Cursor="Hand" Background="Transparent">
          <Path Data="M1.5,8 C4,3.6 12,3.6 14.5,8 C12,12.4 4,12.4 1.5,8 Z" Stroke="#B3FFFFFF" StrokeThickness="1.3" StrokeLineJoin="Round"/>
          <Ellipse Width="4.6" Height="4.6" Fill="#B3FFFFFF"/>
          <Line x:Name="EyeSlash" X1="2.5" Y1="13.5" X2="13.5" Y2="2.5" Stroke="#B3FFFFFF" StrokeThickness="1.5" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
        </Grid>
        <TextBlock x:Name="WorkTime" DockPanel.Dock="Right" Foreground="#80FFFFFF" FontSize="11" FontFamily="Microsoft YaHei UI" Margin="10,0,0,0" VerticalAlignment="Center"/>
        <TextBlock x:Name="Summary" Foreground="#CCFFFFFF" FontSize="11" FontFamily="Microsoft YaHei UI" VerticalAlignment="Center"/>
      </DockPanel>
      <StackPanel x:Name="Quota" Margin="0,0,0,6"/>
      <StackPanel x:Name="Rows"/>
    </StackPanel>
  </Border>
</Window>
'@
$win = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
$rows = $win.FindName('Rows'); $summary = $win.FindName('Summary'); $quotaPanel = $win.FindName('Quota')
$workTime = $win.FindName('WorkTime')
$eye = $win.FindName('EyeBtn'); $eyeSlash = $win.FindName('EyeSlash'); $closeBtn = $win.FindName('CloseBtn')
$closeBtn.ToolTip = $UiText.toTray; $eye.ToolTip = $UiText.eyeTip
$vs = [System.Windows.SystemParameters]
if ($cfg.left -lt $vs::VirtualScreenLeft -or $cfg.left -gt $vs::VirtualScreenLeft + $vs::VirtualScreenWidth - 60 -or
    $cfg.top -lt $vs::VirtualScreenTop -or $cfg.top -gt $vs::VirtualScreenTop + $vs::VirtualScreenHeight - 40) { $cfg.left = 40; $cfg.top = 40 }
$win.Left = $cfg.left; $win.Top = $cfg.top

# Busy lights pulse from a wall-clock phase, so a row rebuild does not restart the pulse.
$script:busyDots = New-Object System.Collections.ArrayList
function Get-PulseOpacity { 0.25 + 0.75 * (0.5 + 0.5 * [math]::Cos([DateTime]::Now.TimeOfDay.TotalMilliseconds / 1600 * 2 * [math]::PI)) }

# Claude Code reports a turn that ended on a question as plain `idle`, so the transcript tail is checked.
$projDir = Join-Path $env:USERPROFILE '.claude\projects'
$script:transcriptPath = @{}   # sessionId -> transcript path
$script:askCache = @{}         # sessionId -> @{ key; asked }

function Find-Transcript($s) {
    $id = [string]$s.sessionId
    $p = $script:transcriptPath[$id]
    if ($p -and (Test-Path $p)) { return $p }
    $slug = ([string]$s.cwd) -replace '[:\\/]', '-'
    $p = Join-Path $projDir "$slug\$id.jsonl"
    if (-not (Test-Path $p)) {
        $hit = Get-ChildItem $projDir -Directory -ErrorAction SilentlyContinue |
            ForEach-Object { Join-Path $_.FullName "$id.jsonl" } | Where-Object { Test-Path $_ } | Select-Object -First 1
        if (-not $hit) { return $null }
        $p = $hit
    }
    $script:transcriptPath[$id] = $p
    $p
}

function Read-Shared([string]$path) {
    $fs = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite, Delete')
    try { (New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8)).ReadToEnd() } finally { $fs.Dispose() }
}

function Read-Tail([string]$path, [int]$bytes) {
    $fs = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite, Delete')
    try {
        $start = [math]::Max(0, $fs.Length - $bytes)
        $fs.Seek($start, 'Begin') | Out-Null
        $buf = New-Object byte[] ($fs.Length - $start)
        $read = $fs.Read($buf, 0, $buf.Length)
        $text = [Text.Encoding]::UTF8.GetString($buf, 0, $read)
        $lines = $text -split "`n"
        if ($start -gt 0 -and $lines.Count -gt 1) { $lines = $lines[1..($lines.Count - 1)] }  # drop partial first line
        $lines
    } finally { $fs.Dispose() }
}

# AskUserQuestion input: { questions: [ { question, options, ... } ] }
function Get-QuestionText($in) {
    $qs = @($in.questions | ForEach-Object { [string]$_.question } | Where-Object { $_ })
    if ($qs.Count) { $qs -join "`n" } else { $UiText.noQuestionText }
}

function Test-AskedUser($s) {
    $path = Find-Transcript $s
    if (-not $path) { return $false }
    $fi = Get-Item $path
    $key = "$($fi.Length)|$($fi.LastWriteTimeUtc.Ticks)"
    $hit = $script:askCache[[string]$s.sessionId]
    if ($hit -and $hit.key -eq $key) { return $hit.asked }

    $asked = $null   # the question text once found
    $askId = $null; $textId = $null
    $results = @{}; $lastText = $null; $lastStop = $null; $sawAssistant = $false
    $lines = Read-Tail $path 524288   # a read failure throws, so it is never cached as "no question"
    for ($k = $lines.Count - 1; $k -ge 0; $k--) {
        $line = $lines[$k].Trim()
        if (-not $line) { continue }
        try { $j = $line | ConvertFrom-Json } catch { continue }   # oversized tool output lines are skipped
        if ($j.isSidechain) { continue }   # subagent traffic is not the main conversation
        $c = $j.message.content
        if ($j.type -eq 'user') {
            # An Esc interrupt ends the turn without a question.
            if ($line -match '"text":"\[Request interrupted by user') { $lastText = $null; break }
            if ($c -is [array] -and ($c | Where-Object { $_.type -eq 'tool_result' })) {
                foreach ($b in $c) { if ($b.type -eq 'tool_result') { $results[[string]$b.tool_use_id] = $true } }
                continue
            }
            if ($j.isMeta) { continue }
            break   # the user's own prompt: everything newer is the current turn
        }
        if ($j.type -ne 'assistant' -or -not ($c -is [array])) { continue }
        if (-not $sawAssistant) { $sawAssistant = $true; $lastStop = [string]$j.message.stop_reason }
        for ($b = $c.Count - 1; $b -ge 0; $b--) {
            $blk = $c[$b]
            if ($blk.type -eq 'tool_use') {
                if ($blk.name -eq 'AskUserQuestion' -and -not $results.ContainsKey([string]$blk.id)) { $asked = Get-QuestionText $blk.input; $askId = [string]$blk.id }
                if ($blk.name -eq 'ExitPlanMode' -and -not $results.ContainsKey([string]$blk.id)) { $asked = $UiText.planPending; $askId = [string]$blk.id }
                if ($blk.name -like '*ccd_turn__wrap_up' -and $blk.input.ask) { $asked = [string]$blk.input.ask; $askId = [string]$blk.id }
            } elseif ($blk.type -eq 'text' -and $null -eq $lastText -and $blk.text.Trim()) {
                $lastText = $blk.text.Trim(); $textId = [string]$j.uuid
            }
        }
        if ($asked) { break }
    }
    # The closing-text rule needs a finished turn: a reply that stopped for a tool call is not a question.
    if (-not $asked -and $lastText -and $lastStop -ne 'tool_use') {
        $last = ($lastText -split "`n" | Where-Object { $_.Trim() } | Select-Object -Last 1).Trim()
        if ($last -match '[？?]\s*\**\s*$') { $asked = ($last -replace '\*\*', '').Trim(); $askId = $textId }
    }
    $script:askCache[[string]$s.sessionId] = @{ key = $key; asked = $asked; id = $askId }
    $asked
}

# Busy session details from the transcript tail, cached by file size + time.
$script:busyCache = @{}
function Format-Action($blk) {
    $in = $blk.input
    $leaf = { param($f) if ($f) { Split-Path ([string]$f) -Leaf } else { '' } }
    $short = { param($t) $t = ([string]$t -replace '\s+', ' ').Trim(); if ($t.Length -gt 60) { $t.Substring(0, 60) + '…' } else { $t } }
    switch -Regex ([string]$blk.name) {
        '^(Edit|MultiEdit|Write|NotebookEdit)$' { return $UiText.actEdit -f (& $leaf $in.file_path) }
        '^Read$'                                { return $UiText.actRead -f (& $leaf $in.file_path) }
        '^(Bash|PowerShell)$'                   { return $UiText.actRun -f (& $short $(if ($in.description) { $in.description } else { $in.command })) }
        '^(Grep|Glob)$'                         { return $UiText.actSearch -f (& $short $in.pattern) }
        '^(Agent|Task)$'                        { return $UiText.actAgent -f (& $short $in.description) }
        '^(WebFetch|WebSearch)$'                { return $UiText.actWeb }
        '^mcp__'                                { return $UiText.actMcp -f (([string]$blk.name -split '__')[-1]) }
        default                                 { return $UiText.actOther -f $blk.name }
    }
}
function Get-BusyInfo($s) {
    $path = Find-Transcript $s
    if (-not $path) { return $null }
    $fi = Get-Item $path
    $key = "$($fi.Length)|$($fi.LastWriteTimeUtc.Ticks)"
    $hit = $script:busyCache[[string]$s.sessionId]
    # A busy transcript changes constantly, so it is re-read at most every 3s.
    if ($hit -and ($hit.key -eq $key -or ([DateTime]::Now - $hit.at).TotalSeconds -lt 3)) { return $hit.info }
    $info = @{ question = $null; action = $null }
    $results = @{}
    $lines = @(Read-Tail $path 65536 | Where-Object { $_.Trim() })
    $stop = [math]::Max(0, $lines.Count - 60)
    for ($k = $lines.Count - 1; $k -ge $stop; $k--) {
        $line = $lines[$k]
        # Cheap text checks first: only assistant lines with a tool call are worth parsing.
        if ($line -match '"isSidechain":true') { continue }
        if ($line -match '"type":"user"') {
            $ms = [regex]::Matches($line, '"tool_use_id":"([^"]+)"')
            if ($ms.Count -eq 0 -and $line -notmatch '"isMeta":true') { break }   # the user's own prompt starts this round
            foreach ($m in $ms) { $results[$m.Groups[1].Value] = $true }
            continue
        }
        if ($line -notmatch '"type":"assistant"' -or $line -notmatch '"type":"tool_use"') { continue }
        try { $j = $line | ConvertFrom-Json } catch { continue }
        $c = @($j.message.content)
        $tool = $null
        for ($b = $c.Count - 1; $b -ge 0; $b--) { if ($c[$b].type -eq 'tool_use') { $tool = $c[$b]; break } }
        if (-not $tool) { continue }
        if (-not $results.ContainsKey([string]$tool.id)) {
            if ($tool.name -eq 'AskUserQuestion') { $info.question = Get-QuestionText $tool.input; $info.qid = [string]$tool.id }
            elseif ($tool.name -eq 'ExitPlanMode') { $info.question = $UiText.planPending; $info.qid = [string]$tool.id }
        }
        $info.action = Format-Action $tool
        break
    }
    $script:busyCache[[string]$s.sessionId] = @{ key = $key; info = $info; at = [DateTime]::Now }
    $info
}
# Subagents still writing their transcript in the last 15s (re-counted every 5s).
$script:subCache = @{}
function Get-SubagentCount($s) {
    $hit = $script:subCache[[string]$s.sessionId]
    if ($hit -and ([DateTime]::Now - $hit.at).TotalSeconds -lt 5) { return $hit.n }
    $n = Get-SubagentCountNow $s
    $script:subCache[[string]$s.sessionId] = @{ n = $n; at = [DateTime]::Now }
    $n
}
function Get-SubagentCountNow($s) {
    $path = Find-Transcript $s
    if (-not $path) { return 0 }
    $dir = Join-Path (Split-Path $path) "$($s.sessionId)\subagents"
    if (-not (Test-Path $dir)) { return 0 }
    $cut = [DateTime]::Now.AddSeconds(-15)
    @(Get-ChildItem $dir -Filter 'agent-*.jsonl' -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -ge $cut }).Count
}

# Process lookups cost ~30ms each, so liveness is re-checked every 15s per pid.
$script:aliveCache = @{}
# The recorded procStart (FILETIME) must match the live process, so a recycled pid is not taken for the session.
function Test-PidAlive([int]$procId, [string]$procStart) {
    $key = "$procId|$procStart"
    $hit = $script:aliveCache[$key]
    if ($hit -and ([DateTime]::Now - $hit.at).TotalSeconds -lt 15) { return $hit.alive }
    $p = Get-Process -Id $procId -ErrorAction SilentlyContinue
    $alive = [bool]$p
    if ($p -and $procStart) {
        try {
            $diff = [math]::Abs(($p.StartTime - [DateTime]::FromFileTime([long]$procStart)).TotalSeconds)
            if ($diff -gt 2) { $alive = $false }
        } catch {}   # StartTime unreadable (e.g. elevated process): keep the pid check alone
    }
    $script:aliveCache[$key] = @{ at = [DateTime]::Now; alive = $alive }
    $alive
}

function Get-Sessions {
    $list = @()
    $script:failedNow = @{}   # pids whose file failed to parse on this poll
    foreach ($f in Get-ChildItem $sessDir -Filter '*.json' -ErrorAction SilentlyContinue) {
        try { $d = Read-Shared $f.FullName | ConvertFrom-Json; if (-not $d) { throw 'empty' } }
        catch {
            $fid = [int]($f.BaseName -replace '\D', '0')
            $script:failedNow[$fid] = $true
            $old = if ($script:lastObj) { $script:lastObj[$fid] } else { $null }
            if ($old -and -not $script:readFails[$fid]) { $list += $old }   # caught mid-rewrite: keep the last good state once
            if ($script:readFails) { $script:readFails[$fid] = $true }
            continue
        }
        if ($script:readFails) { $script:readFails.Remove([int]($f.BaseName -replace '\D', '0')) }
        $pidNum = 0   # a missing or malformed pid skips the file; pid 0 would match the System Idle process
        if ($d.pid -is [array] -or -not [int]::TryParse([string]$d.pid, [ref]$pidNum) -or $pidNum -le 0) { continue }
        $d.pid = $pidNum
        if (-not (Test-PidAlive $pidNum ([string]$d.procStart))) { continue }  # stale file: dead or recycled pid
        if ($d.PSObject.Properties['spare'] -and $d.spare) { continue } # pre-warmed spare, not a real session
        if ($d.PSObject.Properties['entrypoint'] -and $d.entrypoint -eq 'sdk-cli') { continue } # scripted `claude -p` from background tools
        if (-not $d.status) { continue }
        # An idle session whose last turn ended on a question is waiting on the user too.
        if ($d.status -eq 'idle') {
            try {
                $q = try { Test-AskedUser $d } catch { $null }   # unreadable transcript: still check subagents below
                if ($q) {
                    $d.status = 'waiting'
                    $d | Add-Member -Force -NotePropertyName waitingFor -NotePropertyValue $UiText.waitReply
                    $d | Add-Member -Force -NotePropertyName question -NotePropertyValue $q
                    $d | Add-Member -Force -NotePropertyName questionId -NotePropertyValue $script:askCache[[string]$d.sessionId].id
                } else {
                    # The turn has ended but background subagents are still working: not idle.
                    $subs = Get-SubagentCountNow $d
                    if ($subs -gt 0) {
                        $d.status = 'busy'
                        $d | Add-Member -Force -NotePropertyName subagents -NotePropertyValue $subs
                        $d | Add-Member -Force -NotePropertyName action -NotePropertyValue $UiText.subagentsBg
                    }
                }
            } catch {}
        } elseif ($d.status -eq 'waiting') {
            try {
                $info = Get-BusyInfo $d
                if ($info -and $info.question) {
                    $d | Add-Member -Force -NotePropertyName question -NotePropertyValue $info.question
                    $d | Add-Member -Force -NotePropertyName questionId -NotePropertyValue $info.qid
                }
            } catch {}
        } elseif ($d.status -eq 'busy') {
            # A pending question or plan approval may still report busy; otherwise show what it is doing.
            try {
                $info = Get-BusyInfo $d
                if ($info -and $info.question) {
                    $d.status = 'waiting'
                    $d | Add-Member -Force -NotePropertyName waitingFor -NotePropertyValue $(if ($info.question -eq $UiText.planPending) { $UiText.waitPlan } else { $UiText.waitAnswer })
                    $d | Add-Member -Force -NotePropertyName question -NotePropertyValue $info.question
                    $d | Add-Member -Force -NotePropertyName questionId -NotePropertyValue $info.qid
                } elseif ($info -and $info.action) {
                    $d | Add-Member -Force -NotePropertyName action -NotePropertyValue $info.action
                }
                $d | Add-Member -Force -NotePropertyName subagents -NotePropertyValue (Get-SubagentCount $d)
            } catch {}
        }
        $list += $d
    }
    # Stable order: oldest session first, so hidden-name numbering does not jump around.
    @($list | Sort-Object startedAt)
}

# --- Click a row: bring Claude forward and open that session -------------------------------------
# Local Code-tab sessions have no deep link (claude://claude.ai/code/local_* opens a blank window),
# so the sidebar entry is found via UI Automation and invoked.
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type -Namespace SessionLights -Name Mem -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern IntPtr GetCurrentProcess();
[DllImport("kernel32.dll")] public static extern bool SetProcessWorkingSetSize(IntPtr h, IntPtr min, IntPtr max);
'@
Add-Type -Namespace SessionLights -Name U32 -MemberDefinition @'
[DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
[DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr h);
[DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
[DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, IntPtr pid);
[DllImport("user32.dll")] static extern bool AttachThreadInput(uint a, uint b, bool attach);
[DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
public static bool Activate(IntPtr h) {
    if (IsIconic(h)) ShowWindow(h, 9);   // SW_RESTORE
    uint me = GetCurrentThreadId(), fg = GetWindowThreadProcessId(GetForegroundWindow(), IntPtr.Zero);
    bool att = fg != me && AttachThreadInput(me, fg, true);   // share the foreground thread's input state
    BringWindowToTop(h); bool ok = SetForegroundWindow(h);
    if (att) AttachThreadInput(me, fg, false);
    return ok;
}
'@

function Open-ClaudeSession([string]$name) {
    $p = Get-Process -Name 'claude' -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -eq 'Claude' } | Select-Object -First 1
    if (-not $p) { return $UiText.noClaude }
    $h = $p.MainWindowHandle
    [void][SessionLights.U32]::Activate($h)
    if (-not $name) { return $null }

    $AE = [System.Windows.Automation.AutomationElement]
    $CT = [System.Windows.Automation.ControlType]
    $root = $AE::FromHandle($h)
    # Sidebar rows are links in current builds and buttons in older ones.
    $rowType = New-Object System.Windows.Automation.OrCondition(
        (New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, $CT::Hyperlink)),
        (New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, $CT::Button)))
    $walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker
    $side = @()
    for ($try = 0; $try -lt 2; $try++) {   # Chromium builds its accessibility tree on the first query
        $side = @($root.FindAll([System.Windows.Automation.TreeScope]::Descendants, $rowType) | Where-Object {
            $par = $walker.GetParent($_)
            $par -and $par.Current.ClassName -like '*df-nav-scroll-box*'
        })
        if ($side.Count -gt 0) { break }
        if ($try -eq 0) { Start-Sleep -Milliseconds 1500 }
    }
    if ($side.Count -eq 0) {
        # Sidebar collapsed: still fine when the only open pane already shows this session.
        $btnType = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, $CT::Button)
        $btns = @($root.FindAll([System.Windows.Automation.TreeScope]::Descendants, $btnType))
        $panes = @($btns | Where-Object { $_.Current.Name -like '*, rename session' })
        $split = @($btns | Where-Object { $_.Current.Name -eq 'Close split view' })
        if ($split.Count -eq 0 -and $panes.Count -eq 1 -and $panes[0].Current.Name -eq "$name, rename session") { return $null }
        return $UiText.noUi
    }

    # Split view needs no special case: the app focuses the pane already showing the session,
    # otherwise opens it in the focused pane, exactly like a sidebar click.
    # Sidebar names may carry a status suffix; only the suffixes Claude is known to add count.
    $re = '^' + [regex]::Escape($name) + ' (Running|Started by Claude from .+|Open · .+)$'
    $hits = @($side | Where-Object {
        $n = $_.Current.Name
        $n -eq $name -or ($n -match $re -and -not ($script:liveNames -contains $n))
    })
    if ($hits.Count -ne 1) { return $(if ($hits.Count -eq 0) { $UiText.notInSidebar } else { $UiText.ambiguous }) }
    try { $hits[0].GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke() } catch { return $UiText.openFailed }
    $null
}

if ($Probe) {
    Get-Sessions | ForEach-Object { "$($_.status)`t$($_.waitingFor)`t$($_.name)`t$($_.question)" }
    exit
}

# Transitions: flash + sound when a session starts waiting; unread dot when a turn finishes.
$script:prevStatus = @{}   # pid -> last resolved status
$script:unread = @{}       # pid -> $true until clicked or the session works again
$script:flashUntil = @{}   # pid -> DateTime the row stops flashing
$script:flashRows = New-Object System.Collections.ArrayList
$flashSeconds = 2.4        # three 0.8s pulses
$script:waitRounds = @{}   # "pid|statusUpdatedAt|question" -> @{ since; due }: one alert per round, 4s after it appears
$script:scans = 0
$script:readFails = @{}    # pid -> its session file failed to parse on the last poll
$script:lastObj = @{}      # pid -> last session object, to show an interrupted row after it vanishes
$script:ghosts = @{}       # pid -> @{ s; until }

# Claude stops the process of an idle session after a while, which deletes its session file. A session
# that was waiting on the user then stays listed until it is answered, reopened, archived or removed.
$dormantPath = Join-Path $PSScriptRoot 'dormant.json'
$recordsDir = Join-Path $env:APPDATA 'Claude\claude-code-sessions'
$script:dormant = @{}      # session key -> last session object, shown as waiting
$script:dormantIds = @{}   # session key -> negative row id (rows are keyed by pid elsewhere)
$script:recordPath = @{}   # session key -> the desktop app's record for it
$script:dormantCheckedAt = [DateTime]::MinValue
$script:announced = @{}    # session key -> the question last alerted for
function Get-DormantId([string]$key) {
    if (-not $script:dormantIds.ContainsKey($key)) { $script:dormantIds[$key] = -1 - $script:dormantIds.Count }
    $script:dormantIds[$key]
}
function Save-Dormant { try { ConvertTo-Json -InputObject @($script:dormant.Values) -Depth 4 | Set-Content $dormantPath -Encoding UTF8 } catch {} }
# Desktop sessions only: a terminal session that exits cannot be reopened from the sidebar.
function Add-Dormant($s) {
    if (-not ($s.PSObject.Properties['hostSessionId'] -and $s.hostSessionId)) { return $false }
    $key = Get-SessionKey $s
    $d = $s.PSObject.Copy()
    $d.status = 'waiting'; $d.pid = Get-DormantId $key
    $d | Add-Member -Force -NotePropertyName dormant -NotePropertyValue $true
    # The transcript size as the process vanished: unchanged since then means nobody has answered.
    # A cached size can predate a native wait (permission prompt), so it is only the fallback.
    $tp = Find-Transcript $s
    $len = -1
    if ($tp) { try { $len = (Get-Item $tp).Length } catch {} }
    if ($len -lt 0) {
        $ask = $script:askCache[[string]$s.sessionId]
        if (-not ($ask -and $ask.key)) { $ask = $script:busyCache[[string]$s.sessionId] }
        if ($ask -and $ask.key) { $len = [long](($ask.key -split '\|')[0]) }
    }
    $d | Add-Member -Force -NotePropertyName transcriptLength -NotePropertyValue $len
    $script:dormant[$key] = $d
    Save-Dormant
    $true
}
# The desktop app's record of a dormant session: $null once it is deleted, $false while unreadable.
function Read-DormantRecord($d) {
    $key = Get-SessionKey $d
    $p = $script:recordPath[$key]
    if (-not $p -or -not (Test-Path $p)) {
        if (-not (Test-Path $recordsDir)) { return $false }   # unknown layout: never read as deleted
        $p = Get-ChildItem $recordsDir -Recurse -Filter "$key.json" -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName
        if (-not $p) { return $null }
        $script:recordPath[$key] = $p
    }
    $rec = try { Read-Shared $p | ConvertFrom-Json } catch { $null }
    if ($rec) { $rec } else { $false }   # empty or half-written: try again next check
}
function Test-DormantWaiting($d) {
    $rec = Read-DormantRecord $d
    if ($null -eq $rec) { return $false }   # deleted in the app
    if ($rec) {
        if ($rec.isArchived) { return $false }
        # Follow a rename, so a click looks for the current sidebar title.
        if ($rec.title -and [string]$rec.title -ne [string]$d.name) { $d.name = [string]$rec.title; $script:dormantDirty = $true }
    }
    # Answered from somewhere else: the transcript grew and no longer ends on a question.
    # A transcript that is unchanged, missing or unreadable right now proves nothing, so the row stays.
    $tp = Find-Transcript $d
    if (-not $tp) { return $true }
    try { if ((Get-Item $tp).Length -eq $d.transcriptLength) { return $true } } catch { return $true }
    $q = try { Test-AskedUser $d } catch { return $true }
    if (-not $q) { return $false }
    $d.transcriptLength = [long](($script:askCache[[string]$d.sessionId].key -split '\|')[0])   # still asking: no re-read until it grows again
    $qid = $script:askCache[[string]$d.sessionId].id
    $oldQ = $d.question; $oldId = if ($d.PSObject.Properties['questionId']) { $d.questionId } else { $null }
    if ([string]$q -ne [string]$d.question -or [string]$qid -ne [string]$d.questionId) {   # moved on to another unanswered question
        $d | Add-Member -Force -NotePropertyName question -NotePropertyValue $q
        $d | Add-Member -Force -NotePropertyName questionId -NotePropertyValue $qid
        # Another question is a new wait, so a dismissed row returns; an id read late for the same one is not.
        if ([string]$q -ne [string]$oldQ -or ($qid -and $oldId -and [string]$qid -ne [string]$oldId)) {
            $d | Add-Member -Force -NotePropertyName statusUpdatedAt -NotePropertyValue ([DateTimeOffset]::Now.ToUnixTimeMilliseconds())
        }
        $script:dormantDirty = $true
    }
    $true
}
function Update-Dormant($sessions) {
    $live = @{}; foreach ($s in $sessions) { $live[(Get-SessionKey $s)] = $true }
    $check = ([DateTime]::Now - $script:dormantCheckedAt).TotalSeconds -ge 10
    if ($check) { $script:dormantCheckedAt = [DateTime]::Now }
    $script:dormantDirty = $false
    foreach ($key in @($script:dormant.Keys)) {
        if ($live[$key] -or ($check -and -not (Test-DormantWaiting $script:dormant[$key]))) { $script:dormant.Remove($key); $script:dormantDirty = $true }
    }
    if ($script:dormantDirty) { Save-Dormant }
}
if (Test-Path $dormantPath) {
    try {
        $savedDormant = Get-Content $dormantPath -Raw -Encoding UTF8 | ConvertFrom-Json   # PS 5.1 emits the array as one object
        foreach ($d in $savedDormant) {
            $key = Get-SessionKey $d
            if ($key) {
                $d.pid = Get-DormantId $key; $script:dormant[$key] = $d
                $mark = if ($d.PSObject.Properties['questionId'] -and $d.questionId) { $d.questionId } elseif ($d.PSObject.Properties['question']) { [string]$d.question } else { $null }
                if ($mark) { $script:announced[$key] = $mark }   # already alerted before the restart
            }
        }
    } catch {}
}

function Update-Transitions($sessions) {
    $seen = @{}
    foreach ($s in $sessions) {
        $id = [int]$s.pid; $st = [string]$s.status; $seen[$id] = $true
        $script:ghosts.Remove($id)   # back again, so no interrupted row for it
        $prev = $script:prevStatus[$id]
        if ($prev -and $st -eq 'idle' -and $prev -eq 'busy') { $script:unread[$id] = $true }
        if ($st -eq 'waiting') {
            $qid = if ($s.PSObject.Properties['questionId']) { $s.questionId } else { $null }
            $round = if ($qid) { "$id|q|$qid" } elseif ($s.question) { "$id|q|$($s.question)" } else { "$id|t|$($s.statusUpdatedAt)" }
            $w = $script:waitRounds[$round]
            # One alert per question per session, also across a reopen under a new pid.
            $skey = Get-SessionKey $s
            $qmark = if ($qid) { $qid } elseif ($s.question) { [string]$s.question } else { $null }
            if (-not $w) {
                $seenMark = $script:announced[$skey]
                $dd = $script:dormant[$skey]
                if (-not $seenMark -and $dd) { $seenMark = if ($dd.PSObject.Properties['questionId'] -and $dd.questionId) { $dd.questionId } else { [string]$dd.question } }
                $w = @{ since = $null; due = ($script:scans -gt 0 -and -not ($qmark -and $qmark -eq $seenMark)) }; $script:waitRounds[$round] = $w
            }
            if (-not $w.since) { $w.since = [DateTime]::Now }
            foreach ($k in @($script:waitRounds.Keys)) { if ($k -like "$id|*" -and $k -ne $round) { $script:waitRounds[$k].since = $null } }
            if ($w.due -and ([DateTime]::Now - $w.since).TotalSeconds -ge 4) {
                $w.due = $false
                if ($qmark) { $script:announced[$skey] = $qmark }
                $script:flashUntil[$id] = [DateTime]::Now.AddSeconds($flashSeconds)
                if ($cfg.sound) { [System.Media.SystemSounds]::Asterisk.Play() }
                $script:lastSig = $null   # force a rebuild so the row can flash
            }
        }
        if ($st -ne 'waiting') { foreach ($k in @($script:waitRounds.Keys)) { if ($k -like "$id|*") { $script:waitRounds[$k].since = $null } } }
        if ($st -ne 'idle') { $script:unread.Remove($id) }
        $script:prevStatus[$id] = $st
        $script:lastObj[$id] = $s
    }
    foreach ($id in @($script:prevStatus.Keys)) {
        if (-not $seen[$id]) {
            # A desktop session that vanished while waiting (usually Claude stopping the idle process) stays listed.
            # Anything else that vanished mid-turn crashed or was closed, so it keeps a grey row for a moment.
            $kept = $false
            # Gone because its file failed to parse on this poll is not an eviction.
            if ($script:prevStatus[$id] -eq 'waiting' -and $script:lastObj[$id] -and -not $script:failedNow[$id]) {
                $kept = Add-Dormant $script:lastObj[$id]
            }
            if (-not $kept -and $script:prevStatus[$id] -in 'busy', 'waiting' -and $script:lastObj[$id]) {
                $g = $script:lastObj[$id].PSObject.Copy(); $g.status = 'gone'
                $script:ghosts[$id] = @{ s = $g; until = [DateTime]::Now.AddSeconds(8) }
            }
            $sid = if ($script:lastObj[$id]) { [string]$script:lastObj[$id].sessionId } else { '' }
            foreach ($t in $script:askCache, $script:busyCache, $script:subCache, $script:transcriptPath) { $t.Remove($sid) }
            foreach ($t in $script:prevStatus, $script:unread, $script:flashUntil, $script:lastObj, $script:rowNames) { $t.Remove($id) }
            foreach ($k in @($script:waitRounds.Keys)) { if ($k -like "$id|*") { $script:waitRounds.Remove($k) } }
        }
    }
    $script:scans++
    foreach ($id in @($script:ghosts.Keys)) { if ([DateTime]::Now -ge $script:ghosts[$id].until) { $script:ghosts.Remove($id) } }
}

$script:latest = @{}        # pid -> newest session object (tooltips read it when they open)
function Get-RowTip([int]$procId) {
    $s = $script:latest[$procId]
    if (-not $s) { $g = $script:ghosts[$procId]; if ($g) { $s = $g.s } }
    if (-not $s) { return '' }
    $st = [string]$s.status
    $meta = $states[$st]; if (-not $meta) { $meta = @{ label = $st } }
    $hideThis = Test-NameHidden $s
    $name = if ($hideThis) { $UiText.sessionN -f $s.idx } elseif ($s.name) { [string]$s.name } else { Split-Path $s.cwd -Leaf }
    $tip = $meta.label
    if ($st -eq 'waiting' -and $s.PSObject.Properties['waitingFor'] -and $s.waitingFor) { $tip = "$tip · $($s.waitingFor)" }
    if (-not $hideThis -and $s.PSObject.Properties['question'] -and $s.question) {
        $qText = [string]$s.question
        if ($qText.Length -gt 300) { $qText = $qText.Substring(0, 300) + '…' }
        $tip = "$tip`n$($UiText.askPrefix)$qText"
    }
    if ($script:unread[$procId]) { $tip = "$tip · $($UiText.unreadTip)" }
    if ($s.PSObject.Properties['dormant'] -and $s.dormant) { $tip = "$tip`n$($UiText.dormantTip)" }
    if ($st -eq 'gone') { $tip = $UiText.goneTip }
    $src = Get-SessionSource $s; if ($src) { $tip = "$tip`n$($UiText.srcTip -f $src)" }
    if ($st -eq 'busy') {
        if (-not $hideThis -and $s.PSObject.Properties['action'] -and $s.action) { $tip = "$tip`n$($s.action)" }
        $subs = if ($s.PSObject.Properties['subagents']) { [int]$s.subagents } else { 0 }
        if ($subs -gt 0) { $tip = "$tip`n$($UiText.subsTip -f $subs)" }
    }
    # The folder is shown only when the session runs somewhere other than the usual main folder.
    $dirLine = ''
    if ($s.cwd -and ([string]$s.cwd).TrimEnd('\', '/') -ne ([string]$cfg.mainDir).TrimEnd('\', '/')) { $dirLine = "`n$($s.cwd)" }
    if ($hideThis) { "$name`n$tip" } else { "$name`n$tip$dirLine" }
}

$script:rowNames = @{}      # pid -> session name
# ---- Plan quota (Claude + Codex), refreshed every 30s ----
$quotaFile = Join-Path $PSScriptRoot 'quota.json'
$script:quotaFetch = $null
$script:claudeFetch = $null
$script:claudeAtBefore = 0
# Live account-wide limits come from quota-fetch.ps1, run hidden every 2 minutes; Claude is fetched there
# once an hour, or right away when its row is clicked (-Claude).
function Start-QuotaFetch([switch]$Claude) {   # returns whether a fetch is now running
    $slot = if ($Claude) { 'claudeFetch' } else { 'quotaFetch' }
    $cur = Get-Variable -Scope Script -Name $slot -ValueOnly
    if ($cur -and -not $cur.HasExited) { return $true }   # already fetching
    $fetchArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$(Join-Path $PSScriptRoot 'quota-fetch.ps1')`"")
    if ($Claude) { $fetchArgs += '-Claude' }
    try { $p = Start-Process powershell.exe -WindowStyle Hidden -PassThru -ArgumentList $fetchArgs } catch { $p = $null }
    Set-Variable -Scope Script -Name $slot -Value $p
    [bool]$p
}

# Click on the Claude quota row: fetch now, unless a 429 Retry-After is pending or the last try was <20s ago
# (quota-fetch.ps1 would skip the call, so the notice says why instead of claiming an update).
function Request-ClaudeQuota {
    $q = $null; try { $q = Read-Shared $quotaFile | ConvertFrom-Json } catch {}
    $now = [DateTimeOffset]::Now.ToUnixTimeSeconds()
    $left = [long]$q.claudeWaitUntil - $now
    $busy = $script:claudeFetch -and -not $script:claudeFetch.HasExited
    $script:noticeText = if ($left -gt 0) { $UiText.quotaLimited -f (Format-Countdown ([TimeSpan]::FromSeconds($left))) }
        elseif (-not $busy -and ($now - [long]$q.claudeTried) -lt 20) { $UiText.quotaJust }
        elseif (Start-QuotaFetch -Claude) { if (-not $busy) { $script:claudeAtBefore = [long]$q.claude.at }; $UiText.quotaFetching } else { $UiText.quotaFailed }
    $summary.Text = $script:noticeText; $script:noticeUntil = [DateTime]::Now.AddSeconds(4)
}

# After a click's fetch exits: say whether it updated, hit the rate limit, or failed.
function Show-ClaudeFetchResult {
    $q = Read-Shared $quotaFile | ConvertFrom-Json
    $left = [long]$q.claudeWaitUntil - [DateTimeOffset]::Now.ToUnixTimeSeconds()
    $script:noticeText = if ([long]$q.claude.at -gt $script:claudeAtBefore) { $UiText.quotaDone }
        elseif ($left -gt 0) { $UiText.quotaLimited -f (Format-Countdown ([TimeSpan]::FromSeconds($left))) }
        elseif ($q.claudeError -eq 'login') { $UiText.quotaLogin }
        else { $UiText.quotaFailed }
    $summary.Text = $script:noticeText; $script:noticeUntil = [DateTime]::Now.AddSeconds(5)
}

# One source from quota.json, or $null when it is missing or older than $maxMinutes.
function Get-LiveQuota([string]$name, [double]$maxMinutes = 10) {
    if (-not (Test-Path $quotaFile)) { return $null }
    try { $c = (Read-Shared $quotaFile | ConvertFrom-Json).$name } catch { return $null }
    if (-not $c -or -not $c.at) { return $null }
    $at = [DateTimeOffset]::FromUnixTimeSeconds([long]$c.at).LocalDateTime
    if (([DateTime]::Now - $at).TotalMinutes -ge $maxMinutes) { return $null }
    $now = [DateTime]::Now
    # -as: an older quota.json stored a missing reset time as {}, which a [long] cast throws on.
    $fr = if ($c.fhReset -as [long]) { [DateTimeOffset]::FromUnixTimeSeconds([long]$c.fhReset).LocalDateTime } else { $null }
    $sr = if ($c.sdReset -as [long]) { [DateTimeOffset]::FromUnixTimeSeconds([long]$c.sdReset).LocalDateTime } else { $null }
    [pscustomobject]@{
        fh = Get-WindowPct $c.fh $fr; fhReset = $fr
        sd = Get-WindowPct $c.sd $sr; sdReset = $sr
        at = $at; live = $true
    }
}

# Past the reset time the sample says nothing about the new window, so it shows as unknown until the next fetch.
function Get-WindowPct($pct, $reset) {
    if ($null -eq $pct -or ($reset -and $reset -le [DateTime]::Now)) { $null } else { [double]$pct }
}

# Claude: whichever is newer, the last click-fetched values in quota.json or the desktop app's own usage sample.
function Get-ClaudeQuota {
    $live = Get-LiveQuota 'claude' ([double]::MaxValue)
    $p = Join-Path $env:APPDATA 'Claude\plan-usage-history.json'
    if (-not (Test-Path $p)) { return $live }
    try { $j = Read-Shared $p | ConvertFrom-Json } catch { return $live }
    $last = @($j.samples) | Sort-Object t | Select-Object -Last 1
    if (-not $last) { return $live }
    $at = [DateTimeOffset]::FromUnixTimeMilliseconds([long]$last.t).LocalDateTime
    if ($live -and $live.at -ge $at) { return $live }
    # A sample taken before a weekly reset that has since passed belongs to the old window.
    $oldWindow = $live -and $live.sdReset -and $live.sdReset -le [DateTime]::Now -and $at -lt $live.sdReset
    [pscustomobject]@{
        fh = $null; sd = if (-not $oldWindow -and ([DateTime]::Now - $at).TotalHours -lt 168 -and $null -ne $last.u.sd) { [double]$last.u.sd } else { $null }
        fhReset = $null; sdReset = $null; at = $at; no5h = $true
    }
}

$script:codexCache = @{ key = $null; val = $null }
function Get-CodexQuota {
    $live = Get-LiveQuota 'codex'; if ($live) { return $live }
    # Fallback: the rollout logs, which only update when a Codex turn ends.
    $root = Join-Path $(if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $env:USERPROFILE '.codex' }) 'sessions'
    if (-not (Test-Path $root)) { return $null }
    # A long-lived thread keeps writing to an old day folder, so look back two weeks by write time.
    $dirs = 0..13 | ForEach-Object { Join-Path $root ([DateTime]::Today.AddDays(-$_).ToString('yyyy\\MM\\dd')) } | Where-Object { Test-Path $_ }
    $files = @($dirs | ForEach-Object { Get-ChildItem $_ -Filter 'rollout-*.jsonl' -File } | Sort-Object LastWriteTime -Descending | Select-Object -First 5)
    $key = ($files | ForEach-Object { "$($_.FullName)|$($_.Length)" }) -join ';'
    if ($files -and $key -ne $script:codexCache.key) { $script:codexCache = @{ key = $key; val = (Read-CodexRollout $files) } }
    $v = $script:codexCache.val
    if (-not $v) { return $null }
    # The cache keeps raw values; the reset rollover is applied on every read.
    [pscustomobject]@{
        fh = Get-WindowPct $v.fh $v.fhReset; fhReset = $v.fhReset
        sd = Get-WindowPct $v.sd $v.sdReset; sdReset = $v.sdReset
        at = $v.at
    }
}

function Read-CodexRollout($files) {
    # Each file's newest limits line, then the newest of those by its own timestamp: a file can be written
    # last by an event without limits while another thread logged newer ones.
    $line = $null; $best = ''
    foreach ($f in $files) {
        $l = Read-Tail $f.FullName 1MB | Where-Object { $_ -match '"rate_limits":\{"limit_id":"codex"' } | Select-Object -Last 1
        $ts = if ($l -and $l -match '"timestamp":"([^"]+)"') { $matches[1] } else { '' }
        if ($l -and (-not $line -or $ts -gt $best)) { $line = $l; $best = $ts }
    }
    $val = $script:codexCache.val
    if ($line) {
        $parseWin = { param($name)
            if ($line -match ('"' + $name + '":\{"used_percent":([\d.]+),"window_minutes":\d+,"resets_at":(\d+)')) {
                @{ pct = [double]$matches[1]; reset = [DateTimeOffset]::FromUnixTimeSeconds([long]$matches[2]).LocalDateTime }
            }
        }
        $p = & $parseWin 'primary'; $s = & $parseWin 'secondary'
        $at = if ($line -match '"timestamp":"([^"]+)"') { ([DateTimeOffset]::Parse($matches[1])).LocalDateTime } else { $files[0].LastWriteTime }
        $val = [pscustomobject]@{
            fh = if ($p) { $p.pct } else { $null }; fhReset = if ($p) { $p.reset } else { $null }
            sd = if ($s) { $s.pct } else { $null }; sdReset = if ($s) { $s.reset } else { $null }
            at = $at
        }
    }
    $val
}

function Format-Countdown([TimeSpan]$d) {
    if ($d.TotalHours -ge 24) { '{0}d{1}h' -f [int][math]::Floor($d.TotalDays), $d.Hours }
    elseif ($d.TotalHours -ge 1) { '{0}h{1:00}m' -f [int][math]::Floor($d.TotalHours), $d.Minutes }
    else { '{0}m' -f [int][math]::Max(1, [math]::Ceiling($d.TotalMinutes)) }
}

function New-QuotaCell($label, $pct, $reset) {
    $sp = New-Object System.Windows.Controls.StackPanel
    $sp.Orientation = 'Horizontal'; $sp.Margin = '0,0,10,0'
    $l = New-Object System.Windows.Controls.TextBlock
    $l.Text = $label; $l.Foreground = Get-Brush '#99FFFFFF'; $l.FontSize = 11; $l.Margin = '0,0,4,0'; $l.VerticalAlignment = 'Center'
    $sp.Children.Add($l) | Out-Null
    $color = if ($null -eq $pct) { '#6B7280' } elseif ($pct -ge 85) { '#F87171' } elseif ($pct -ge 60) { '#F59E0B' } else { '#22C55E' }
    $track = New-Object System.Windows.Controls.Border
    $track.Width = 40; $track.Height = 4; $track.CornerRadius = 2; $track.Background = Get-Brush '#33FFFFFF'; $track.VerticalAlignment = 'Center'
    $fill = New-Object System.Windows.Controls.Border
    $fill.HorizontalAlignment = 'Left'; $fill.CornerRadius = 2; $fill.Background = Get-Brush $color
    $fill.Width = if ($null -eq $pct) { 0 } else { 40 * [math]::Min(100, [math]::Max(0, $pct)) / 100 }
    $track.Child = $fill
    $sp.Children.Add($track) | Out-Null
    $v = New-Object System.Windows.Controls.TextBlock
    $v.Text = if ($null -eq $pct) { '—' } else { '{0:0}%' -f $pct }
    $v.Foreground = Get-Brush $color; $v.FontSize = 11; $v.Width = 32; $v.TextAlignment = 'Right'; $v.VerticalAlignment = 'Center'
    # Used up: show how long until the window resets instead of a flat 100%.
    if ($null -ne $pct -and $pct -ge 100 -and $reset -and $reset -gt [DateTime]::Now) {
        $v.Text = $UiText.quotaBack -f (Format-Countdown ($reset - [DateTime]::Now))
        $v.Width = [double]::NaN; $v.Margin = '6,0,0,0'
    }
    $sp.Children.Add($v) | Out-Null
    $sp
}

# Today's work start, as KindleDash shows it: the earliest logon / wake after 05:00, or KindleDash
# publish.py's record of the first return after 3h idle (for nights the PC stays on).
$workStatePath = 'E:\KindleDash\server\workstart-state.json'
$script:workEvent = @{ day = $null; at = $null; checkedAt = [DateTime]::MinValue; returned = $null }
function Update-WorkStart {
    $today = [DateTime]::Today
    if ($script:workEvent.day -ne $today) { $script:workEvent = @{ day = $today; at = $null; checkedAt = [DateTime]::MinValue; returned = $null } }
    # The event query costs ~0.25s: once found it stays for the day, otherwise retry every 10 minutes.
    if (-not $script:workEvent.at -and ([DateTime]::Now - $script:workEvent.checkedAt).TotalMinutes -ge 10 -and [DateTime]::Now.Hour -ge 5) {
        $script:workEvent.checkedAt = [DateTime]::Now
        $since = $today.AddHours(5).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss')
        $xp = "*[System[TimeCreated[@SystemTime>='$since'] and ((Provider[@Name='Microsoft-Windows-Winlogon'] and EventID=7001) or (Provider[@Name='Microsoft-Windows-Kernel-Power'] and EventID=131))]]"
        try { $ev = Get-WinEvent -LogName System -FilterXPath $xp -Oldest -MaxEvents 1 -ErrorAction Stop; if ($ev) { $script:workEvent.at = $ev.TimeCreated } } catch {}
    }
    $found = @($script:workEvent.at)
    if (Test-Path $workStatePath) {
        try {
            $r = [string](Read-Shared $workStatePath | ConvertFrom-Json).returned
            if ($r) { $t = [DateTimeOffset]::Parse($r, [Globalization.CultureInfo]::InvariantCulture).LocalDateTime; if ($t.Date -eq $today) { $script:workEvent.returned = $t } }
        } catch {}
    }
    $found += $script:workEvent.returned   # last good read, so a half-written state file does not blank the time
    $at = @($found | Where-Object { $_ } | Sort-Object) | Select-Object -First 1
    $workTime.Inlines.Clear()
    if ($at -and -not $cfg.compact) {
        # A clock glyph marks what the bare time is (the user wanted no 上班 word in front).
        $icon = New-Object System.Windows.Documents.Run ([string][char]0xE823)
        $icon.FontFamily = 'Segoe MDL2 Assets'; $icon.FontSize = 10
        $workTime.Inlines.Add($icon); $workTime.Inlines.Add((New-Object System.Windows.Documents.Run (' ' + $at.ToString('HH:mm'))))
    }
    $workTime.ToolTip = if ($at) { $UiText.workTip -f $at.ToString('HH:mm') } else { $null }
    $workTime.Visibility = if ($at -and -not $cfg.compact) { 'Visible' } else { 'Collapsed' }
}

function Update-Quota {
    $quotaPanel.Children.Clear()
    if ($cfg.compact) { $quotaPanel.Visibility = 'Collapsed'; return }
    $items = @(
        # Claude is always drawn (unknown values when nothing is known yet): its row is the only way to fetch it.
        @{ name = 'Claude'; q = $(try { Get-ClaudeQuota } catch { $null }) }
        @{ name = 'Codex'; q = $(try { Get-CodexQuota } catch { $null }) }
    ) | Where-Object { $_.q -or $_.name -eq 'Claude' }
    if (-not $items) { $quotaPanel.Visibility = 'Collapsed'; return }
    $quotaPanel.Visibility = 'Visible'
    foreach ($it in $items) {
        $q = $it.q
        if ($it.name -eq 'Claude' -and -not $q) { $q = [pscustomobject]@{ fh = $null; sd = $null; fhReset = $null; sdReset = $null; at = $null } }
        # Claude shows its weekly figure only; the 5h window is never drawn.
        if ($it.name -eq 'Claude') { $q | Add-Member -Force -NotePropertyName no5h -NotePropertyValue $true }
        $row = New-Object System.Windows.Controls.StackPanel
        $row.Orientation = 'Horizontal'; $row.Margin = '0,1,0,1'; $row.Background = Get-Brush '#01000000'  # hit-testable for the tooltip
        $n = New-Object System.Windows.Controls.TextBlock
        $n.Text = $it.name; $n.Foreground = Get-Brush '#CCFFFFFF'; $n.FontSize = 11; $n.Width = 48
        $n.FontFamily = 'Microsoft YaHei UI'; $n.VerticalAlignment = 'Center'
        $row.Children.Add($n) | Out-Null
        # Weekly first: Claude has no 5h figure, so its row simply ends after the weekly cell.
        $row.Children.Add((New-QuotaCell $UiText.quotaWeek $q.sd $q.sdReset)) | Out-Null
        if (-not $q.PSObject.Properties['no5h']) { $row.Children.Add((New-QuotaCell $UiText.quota5h $q.fh $q.fhReset)) | Out-Null }
        if ($q.at -and ([DateTime]::Now - $q.at).TotalMinutes -gt 30) {   # an old sample says so instead of passing as current
            $ts = New-Object System.Windows.Controls.TextBlock
            $day = ([DateTime]::Today - $q.at.Date).Days
            $when = if ($day -le 0) { $q.at.ToString('HH:mm') } elseif ($day -eq 1) { "$($UiText.yesterday) $($q.at.ToString('HH:mm'))" } else { $q.at.ToString('MM-dd HH:mm') }
            $ts.Text = $UiText.quotaAt -f $when; $ts.Foreground = Get-Brush '#66FFFFFF'; $ts.FontSize = 10; $ts.VerticalAlignment = 'Center'
            $row.Children.Add($ts) | Out-Null
        }
        $tip = @(); if ($q.at) { $tip += $UiText.quotaUpdated -f $q.at.ToString('MM-dd HH:mm') }
        if ($q.fhReset -and -not $q.PSObject.Properties['no5h']) { $tip += $UiText.quotaReset -f $UiText.quota5h, $q.fhReset.ToString('MM-dd HH:mm') }
        if ($q.sdReset) { $tip += $UiText.quotaReset -f $UiText.quotaWeek, $q.sdReset.ToString('MM-dd HH:mm') }
        if ($q.at -and (($null -eq $q.fh -and -not $q.PSObject.Properties['no5h']) -or $null -eq $q.sd)) { $tip += $UiText.quotaStale }
        if ($it.name -eq 'Claude' -and $q.at -and -not $q.PSObject.Properties['live']) { $tip += $UiText.quotaClaudeSrc }
        if ($it.name -eq 'Claude') { $tip += $UiText.quotaClick; $row.Tag = 'claude-quota'; $row.Cursor = 'Hand' }
        $row.ToolTip = $tip -join "`n"
        $quotaPanel.Children.Add($row) | Out-Null
    }
}

$script:noticeUntil = $null # a click result shown in the header for a few seconds
$script:lastSig = $null
function Update-View {
    $sessions = @(Get-Sessions)   # @() on the call: an empty result is $null otherwise
    Update-Transitions $sessions
    Update-Dormant $sessions
    $dormantRows = @($script:dormant.Values | Sort-Object startedAt)
    # Number by start order (stable when names are hidden), then show waiting sessions first.
    $k = 0; foreach ($s in @($sessions) + $dormantRows) { $k++; $s | Add-Member -Force -NotePropertyName idx -NotePropertyValue $k }
    $script:latest = @{}; foreach ($s in @($sessions) + $dormantRows) { $script:latest[[int]$s.pid] = $s }
    $script:liveNames = @(@($sessions) + $dormantRows | ForEach-Object { [string]$_.name } | Where-Object { $_ })
    # A dismissed row comes back once its session moves on (a status change or another question). An idle
    # with the same mark is a transcript read that failed this poll, so the record stays.
    $dropped = $false
    foreach ($s in @($sessions) + $dormantRows) {
        $d = $cfg.dismissed.PSObject.Properties[(Get-SessionKey $s)]
        if (-not $d) { continue }
        # A record with an id outlives a poll that read none (a reopened session's transcript can be busy).
        $unread = -not $d.Value.EndsWith('|') -and (Get-WaitMark $s).EndsWith('|')
        if (-not $unread -and -not (Test-SameWait $d.Value $s)) { $cfg.dismissed.PSObject.Properties.Remove($d.Name); $dropped = $true }
        elseif ($d.Value -ne (Get-WaitMark $s) -and $d.Value.EndsWith('|') -and [string]$s.status -eq 'waiting') { $d.Value = Get-WaitMark $s; $dropped = $true }   # id now known
    }
    if ($dropped) { Save-Cfg }
    $shown = @($sessions | Where-Object { -not (Test-Dismissed $_) })
    $anyDismissed = $shown.Count -lt @($sessions).Count
    $sessions = $shown
    $shown = @($dormantRows | Where-Object { -not (Test-Dismissed $_) })
    if ($shown.Count -lt $dormantRows.Count) { $anyDismissed = $true }
    $dormantRows = $shown
    # Waiting first, then working and just-interrupted rows; idle ones last, under a fold toggle.
    $sessions = @(@($sessions | Where-Object { $_.status -eq 'waiting' }) + $dormantRows +
                  @($sessions | Where-Object { $_.status -notin 'waiting', 'idle' }) +
                  @($script:ghosts.Values | ForEach-Object { $_.s }) +
                  @($sessions | Where-Object { $_.status -eq 'idle' }))
    # Skip the rebuild when nothing visible changed.
    $sig = (@($sessions | ForEach-Object {
        "$($_.pid)|$($_.status)|$($_.waitingFor)|$($_.name)|$($_.question)|$($_.subagents)|$($script:unread[[int]$_.pid])"
    }) -join ';') + "|$($cfg.hideNames)|$($cfg.compact)|$($cfg.collapseIdle)|$($cfg.hiddenSessions -join ',')|$(@($cfg.dismissed.PSObject.Properties.Name) -join ',')|$anyDismissed"
    if ($sig -eq $script:lastSig) { return }
    $script:lastSig = $sig
    $rows.Children.Clear()
    $script:busyDots.Clear()
    $script:flashRows.Clear()
    $n = @{ busy = 0; waiting = 0; idle = 0 }
    $idleTotal = @($sessions | Where-Object { [string]$_.status -eq 'idle' }).Count
    $script:idleToggle = $null
    $i = 0
    foreach ($s in $sessions) {
        $i++
        $st = [string]$s.status
        if ($n.ContainsKey($st)) { $n[$st]++ }
        if ($st -eq 'idle' -and -not $script:idleToggle) {
            # One clickable line above the idle rows folds them away.
            $tg = New-Object System.Windows.Controls.TextBlock
            $arrow = if ($cfg.collapseIdle) { '▸' } else { '▾' }
            $tg.Text = if ($cfg.compact) { "$arrow $idleTotal" } else { "$arrow " + ($UiText.idleFold -f $idleTotal) }
            $tg.Foreground = Get-Brush '#99FFFFFF'; $tg.FontSize = 10.5; $tg.FontFamily = 'Microsoft YaHei UI'
            $tg.Margin = '0,4,0,1'; $tg.Cursor = 'Hand'; $tg.Background = [System.Windows.Media.Brushes]::Transparent
            $tg.ToolTip = $UiText.idleFoldTip
            $tg.Add_MouseLeftButtonUp({ param($sender, $e)
                $e.Handled = $true; $cfg.collapseIdle = -not $cfg.collapseIdle; Save-Cfg; Update-View
            })
            $script:idleToggle = $tg
            $rows.Children.Add($tg) | Out-Null
        }
        # A finished-but-unseen idle row stays visible when folded.
        if ($st -eq 'idle' -and $cfg.collapseIdle -and -not $script:unread[[int]$s.pid]) { continue }
        $meta = $states[$st]; if (-not $meta) { $meta = @{ color = '#9CA3AF'; label = $st } }

        $row = New-Object System.Windows.Controls.StackPanel
        $row.Orientation = 'Horizontal'; $row.Margin = '0,2,0,2'

        $dot = New-Object System.Windows.Shapes.Ellipse
        $dot.Width = 11; $dot.Height = 11; $dot.Fill = Get-Brush $meta.color
        $dot.Margin = '0,0,8,0'; $dot.VerticalAlignment = 'Center'
        $glow = New-Object System.Windows.Media.Effects.DropShadowEffect
        $glow.Color = [Windows.Media.ColorConverter]::ConvertFromString($meta.color)
        $glow.BlurRadius = 8; $glow.ShadowDepth = 0; $glow.Opacity = 0.9
        if ($st -ne 'busy') { $dot.Effect = $glow }  # blur on an animated dot is costly on a transparent window
        if ($st -eq 'busy') { $dot.Opacity = Get-PulseOpacity; [void]$script:busyDots.Add($dot) }
        $row.Children.Add($dot) | Out-Null

        $unreadDot = $null
        if ($script:unread[[int]$s.pid]) {
            $unreadDot = New-Object System.Windows.Shapes.Ellipse
            $unreadDot.Width = 6; $unreadDot.Height = 6; $unreadDot.Fill = Get-Brush '#F87171'
            $unreadDot.VerticalAlignment = 'Center'; $unreadDot.Margin = '0,0,8,0'
        }
        if ($cfg.compact -and $unreadDot) { $row.Children.Add($unreadDot) | Out-Null }

        if ($st -ne 'gone') { $script:rowNames[[int]$s.pid] = [string]$s.name }   # real name for click-to-open, even when hidden
        $name = if (Test-NameHidden $s) { $UiText.sessionN -f $s.idx } elseif ($s.name) { [string]$s.name } else { Split-Path $s.cwd -Leaf }
        $subs = if ($s.PSObject.Properties['subagents']) { [int]$s.subagents } else { 0 }

        if (-not $cfg.compact) {
            $t = New-Object System.Windows.Controls.TextBlock
            $t.Text = $name; $t.Foreground = Get-Brush '#EEFFFFFF'; $t.FontSize = 12
            $t.FontFamily = 'Microsoft YaHei UI'; $t.MaxWidth = 200; $t.TextTrimming = 'CharacterEllipsis'
            $t.VerticalAlignment = 'Center'; $t.Margin = '0,0,10,0'
            $row.Children.Add($t) | Out-Null
            $src = Get-SessionSource $s
            if ($src) {
                $srcText = New-Object System.Windows.Controls.TextBlock
                $srcText.Text = $src; $srcText.Foreground = Get-Brush '#80FFFFFF'; $srcText.FontSize = 10
                $srcText.FontFamily = 'Microsoft YaHei UI'; $srcText.VerticalAlignment = 'Center'; $srcText.Margin = '-4,0,10,0'
                $row.Children.Add($srcText) | Out-Null
            }
            if ($unreadDot) { $row.Children.Add($unreadDot) | Out-Null }

            $a = New-Object System.Windows.Controls.TextBlock
            $a.Text = $meta.label   # no durations: the user wants the state only
            if ($st -eq 'busy' -and $subs -gt 0) { $a.Text = "$($meta.label) ×$subs" }
            $a.Foreground = Get-Brush $meta.color; $a.FontSize = 11; $a.FontFamily = 'Microsoft YaHei UI'
            $a.VerticalAlignment = 'Center'
            $row.Children.Add($a) | Out-Null
        }
        if (-not $cfg.hideNames -and $st -ne 'gone') {
            $rowEye = New-Object System.Windows.Controls.Grid
            $rowEye.Width = 13; $rowEye.Height = 13; $rowEye.Margin = '8,0,0,0'; $rowEye.VerticalAlignment = 'Center'
            $rowEye.Background = [System.Windows.Media.Brushes]::Transparent; $rowEye.Cursor = 'Hand'; $rowEye.Visibility = 'Hidden'
            $rowEye.ToolTip = $UiText.rowEyeTip; $rowEye.Tag = Get-SessionKey $s
            $eyePath = New-Object System.Windows.Shapes.Path
            $eyePath.Data = [System.Windows.Media.Geometry]::Parse('M1,6.5 C3,3 10,3 12,6.5 C10,10 3,10 1,6.5 Z')
            $eyePath.Stroke = Get-Brush '#99FFFFFF'; $eyePath.StrokeThickness = 1.1
            $pupil = New-Object System.Windows.Shapes.Ellipse; $pupil.Width = 3.6; $pupil.Height = 3.6; $pupil.Fill = Get-Brush '#99FFFFFF'
            [void]$rowEye.Children.Add($eyePath); [void]$rowEye.Children.Add($pupil)
            if ($cfg.hiddenSessions -contains $rowEye.Tag) {
                $slash = New-Object System.Windows.Shapes.Line
                $slash.X1 = 2; $slash.Y1 = 11; $slash.X2 = 11; $slash.Y2 = 2; $slash.Stroke = Get-Brush '#99FFFFFF'; $slash.StrokeThickness = 1.3
                [void]$rowEye.Children.Add($slash)
            }
            $rowEye.Add_MouseLeftButtonUp({ param($sender, $e)
                $k = [string]$sender.Tag
                $cfg.hiddenSessions = if ($cfg.hiddenSessions -contains $k) { @($cfg.hiddenSessions | Where-Object { $_ -ne $k }) } else { @($cfg.hiddenSessions) + $k }
                $e.Handled = $true; Save-Cfg; Update-View
            })
            [void]$row.Children.Add($rowEye)
        }
        if ($st -eq 'waiting') {
            # Hover-only x: hide this waiting row until the session moves on.
            $rowX = New-Object System.Windows.Controls.Grid
            $rowX.Width = 13; $rowX.Height = 13; $rowX.Margin = '6,0,0,0'; $rowX.VerticalAlignment = 'Center'
            $rowX.Background = [System.Windows.Media.Brushes]::Transparent; $rowX.Cursor = 'Hand'; $rowX.Visibility = 'Hidden'
            $rowX.ToolTip = $UiText.dismissTip; $rowX.Tag = [int]$s.pid
            foreach ($ln in @(@(3, 3, 10, 10), @(10, 3, 3, 10))) {
                $l = New-Object System.Windows.Shapes.Line
                $l.X1 = $ln[0]; $l.Y1 = $ln[1]; $l.X2 = $ln[2]; $l.Y2 = $ln[3]; $l.Stroke = Get-Brush '#99FFFFFF'; $l.StrokeThickness = 1.3
                [void]$rowX.Children.Add($l)
            }
            $rowX.Add_MouseLeftButtonUp({ param($sender, $e)
                $e.Handled = $true
                $rs = $script:latest[[int]$sender.Tag]; if (-not $rs -or -not $rs.statusUpdatedAt) { return }
                $cfg.dismissed | Add-Member -Force -NotePropertyName (Get-SessionKey $rs) -NotePropertyValue (Get-WaitMark $rs)
                Save-Cfg; Update-View
            })
            [void]$row.Children.Add($rowX)
        }
        # Wrapped in a Border so the row can flash; Tag carries the pid for click handling.
        $cell = New-Object System.Windows.Controls.Border
        $cell.CornerRadius = 4; $cell.Padding = '4,1,4,1'; $cell.Margin = '-4,0,-4,0'
        $cell.Background = [System.Windows.Media.Brushes]::Transparent; $cell.Tag = [int]$s.pid
        $cell.Child = $row
        $cell.ToolTip = ' '   # placeholder; filled when it opens
        $cell.Add_ToolTipOpening({ param($sender, $e) $sender.ToolTip = Get-RowTip ([int]$sender.Tag) })
        # The row's own eye button only shows while the row is hovered.
        $cell.Add_MouseEnter({ param($sender, $e) foreach ($x in $sender.Child.Children) { if ($x -is [System.Windows.Controls.Grid]) { $x.Visibility = 'Visible' } } })
        $cell.Add_MouseLeave({ param($sender, $e) foreach ($x in $sender.Child.Children) { if ($x -is [System.Windows.Controls.Grid]) { $x.Visibility = 'Hidden' } } })
        if ($script:flashUntil.ContainsKey([int]$s.pid)) { [void]$script:flashRows.Add($cell) }
        $rows.Children.Add($cell) | Out-Null
    }
    if ($i -eq 0 -and -not $anyDismissed) {   # all rows dismissed is not "no sessions"
        $empty = New-Object System.Windows.Controls.TextBlock
        $empty.Text = $UiText.empty; $empty.Foreground = Get-Brush '#88FFFFFF'; $empty.FontSize = 11
        $empty.FontFamily = 'Microsoft YaHei UI'
        $rows.Children.Add($empty) | Out-Null
    }
    $summary.Text = if ($cfg.compact) { 'Claude' } else { $UiText.summary -f $n.busy, $n.waiting, $n.idle }
    Update-Tray $n ($n.busy + $n.waiting + $n.idle)
    $eyeSlash.Visibility = if ($cfg.hideNames) { 'Visible' } else { 'Collapsed' }
}

# Drag anywhere to move; position is remembered.
$win.Add_MouseLeftButtonDown({ param($sender, $e)
    if ($eye.IsMouseOver -or $closeBtn.IsMouseOver -or ($script:idleToggle -and $script:idleToggle.IsMouseOver)) { return }
    foreach ($c in @($rows.Children)) {
        if ($c.Tag -and $c.IsMouseOver) { foreach ($x in $c.Child.Children) { if ($x -is [System.Windows.Controls.Grid] -and $x.IsMouseOver) { return } } }
    }
    # Note the row before DragMove: its mouse capture leaves IsMouseOver stale afterwards.
    $procId = 0
    foreach ($c in @($rows.Children)) { if ($c.Tag -and $c.IsMouseOver) { $procId = [int]$c.Tag; break } }
    $quotaHit = @($quotaPanel.Children | Where-Object { $_.Tag -eq 'claude-quota' -and $_.IsMouseOver }).Count -gt 0
    $x0 = $win.Left; $y0 = $win.Top
    try { $win.DragMove() } catch {}
    if ([math]::Abs($win.Left - $x0) -gt 3 -or [math]::Abs($win.Top - $y0) -gt 3) { $cfg.left = [int]$win.Left; $cfg.top = [int]$win.Top; Save-Cfg; return }
    if ($quotaHit) { Request-ClaudeQuota; return }
    # A click (moved 3px or less) opens that session in Claude and clears its unread dot.
    if (-not $procId) { return }
    if ($script:unread.ContainsKey($procId)) { $script:unread.Remove($procId); Update-View }
    $msg = $null
    # A dormant row is re-read at click time, so a rename since the last check is followed.
    $rs = $script:latest[$procId]
    if ($rs -and $rs.PSObject.Properties['dormant'] -and $rs.dormant) {
        $rec = Read-DormantRecord $rs
        # Archived or deleted since the last check: drop the row rather than open a namesake.
        if ($null -eq $rec -or ($rec -and $rec.isArchived)) { $script:dormant.Remove((Get-SessionKey $rs)); Save-Dormant; Update-View; return }
        if ($rec -is [bool]) { $script:noticeText = $UiText.openFailed; $summary.Text = $script:noticeText; $script:noticeUntil = [DateTime]::Now.AddSeconds(3); return }
        if ($rec -and $rec.title) { $rs.name = [string]$rec.title; $script:rowNames[$procId] = [string]$rec.title }
    }
    try { $msg = Open-ClaudeSession $script:rowNames[$procId] } catch { $msg = $UiText.openFailed }
    if ($msg) { $script:noticeText = $msg; $summary.Text = $msg; $script:noticeUntil = [DateTime]::Now.AddSeconds(3) }
})
$eye.Add_MouseLeftButtonUp({ $cfg.hideNames = -not $cfg.hideNames; Save-Cfg; Update-View })
$closeBtn.Add_MouseLeftButtonUp({ Hide-Lights })

# Right-click menu: hide names, compact (lights only), exit.
$menu = New-Object System.Windows.Controls.ContextMenu
$miRow = New-Object System.Windows.Controls.MenuItem   # per-row: hide/show just this session's name
$miRemove = New-Object System.Windows.Controls.MenuItem; $miRemove.Header = $UiText.removeRow   # dormant rows only
$miRowSep = New-Object System.Windows.Controls.Separator
$script:menuRowKey = $null; $script:menuRowDormant = $false
$miHide = New-Object System.Windows.Controls.MenuItem; $miHide.Header = $UiText.hideAll; $miHide.IsCheckable = $true
$miCompact = New-Object System.Windows.Controls.MenuItem; $miCompact.Header = $UiText.compact; $miCompact.IsCheckable = $true
$miSound = New-Object System.Windows.Controls.MenuItem; $miSound.Header = $UiText.sound; $miSound.IsCheckable = $true
$miExit = New-Object System.Windows.Controls.MenuItem; $miExit.Header = $UiText.exit
$menu.Items.Add($miRow) | Out-Null; $menu.Items.Add($miRemove) | Out-Null; $menu.Items.Add($miRowSep) | Out-Null
$menu.Items.Add($miHide) | Out-Null; $menu.Items.Add($miCompact) | Out-Null; $menu.Items.Add($miSound) | Out-Null
$menu.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null; $menu.Items.Add($miExit) | Out-Null
# Which row was right-clicked? Read it before the menu opens: once open, the menu captures the mouse.
$win.Add_ContextMenuOpening({
    $script:menuRowKey = $null; $script:menuRowDormant = $false
    foreach ($c in @($rows.Children)) {
        if ($c.Tag -and $c.IsMouseOver -and $script:latest[[int]$c.Tag]) {
            $rs = $script:latest[[int]$c.Tag]
            $script:menuRowKey = Get-SessionKey $rs
            $script:menuRowDormant = [bool]($rs.PSObject.Properties['dormant'] -and $rs.dormant)
        }
    }
})
$menu.Add_Opened({
    $miHide.IsChecked = [bool]$cfg.hideNames; $miCompact.IsChecked = [bool]$cfg.compact; $miSound.IsChecked = [bool]$cfg.sound
    $show = [bool]$script:menuRowKey -and -not $cfg.hideNames
    $miRow.Visibility = if ($show) { 'Visible' } else { 'Collapsed' }
    $miRemove.Visibility = if ($script:menuRowDormant) { 'Visible' } else { 'Collapsed' }
    $miRowSep.Visibility = if ($show -or $script:menuRowDormant) { 'Visible' } else { 'Collapsed' }
    if ($show) { $miRow.Header = if ($cfg.hiddenSessions -contains $script:menuRowKey) { $UiText.showRowName } else { $UiText.hideRowName } }
})
$miRow.Add_Click({
    $k = $script:menuRowKey; if (-not $k) { return }
    $cfg.hiddenSessions = if ($cfg.hiddenSessions -contains $k) { @($cfg.hiddenSessions | Where-Object { $_ -ne $k }) } else { @($cfg.hiddenSessions) + $k }
    Save-Cfg; Update-View
})
$miRemove.Add_Click({
    $k = $script:menuRowKey; if (-not $k) { return }
    $script:dormant.Remove($k); Save-Dormant; Update-View
})
$miSound.Add_Click({ $cfg.sound = $miSound.IsChecked; Save-Cfg })
$miHide.Add_Click({ $cfg.hideNames = $miHide.IsChecked; Save-Cfg; Update-View })
$miCompact.Add_Click({ $cfg.compact = $miCompact.IsChecked; Save-Cfg; Update-View; Update-Quota; Update-WorkStart })
$miExit.Add_Click({ Exit-Lights })
$win.ContextMenu = $menu

# --- Tray icon: shows the most urgent state (waiting > busy > idle); ✕ hides the window here ---------
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
# Icons of killed processes stay in the tray until the mouse passes over them. A mouse-move sweep over
# the tray toolbars makes Explorer notice and drop them. It only sends moves, never clicks.
Add-Type -Namespace SessionLights -Name Tray -MemberDefinition @'
[DllImport("user32.dll")] static extern IntPtr FindWindow(string c, string w);
[DllImport("user32.dll")] static extern IntPtr FindWindowEx(IntPtr p, IntPtr a, string c, string w);
[DllImport("user32.dll")] static extern bool GetClientRect(IntPtr h, out RECT r);
[DllImport("user32.dll")] static extern IntPtr SendMessageTimeout(IntPtr h, uint m, IntPtr w, IntPtr l, uint flags, uint ms, out IntPtr res);
public struct RECT { public int Left, Top, Right, Bottom; }
static void Sweep(IntPtr tb) {
    RECT r; IntPtr res; if (tb == IntPtr.Zero || !GetClientRect(tb, out r)) return;
    for (int x = 0; x < r.Right; x += 4) for (int y = 0; y < r.Bottom; y += 4)   // WM_MOUSEMOVE, SMTO_ABORTIFHUNG
        if (SendMessageTimeout(tb, 0x0200, IntPtr.Zero, (IntPtr)((y << 16) | (x & 0xFFFF)), 2, 50, out res) == IntPtr.Zero) return;
}
public static IntPtr[] Toolbars() {
    IntPtr tray = FindWindow("Shell_TrayWnd", null);
    IntPtr notify = FindWindowEx(tray, IntPtr.Zero, "TrayNotifyWnd", null);
    IntPtr pager = FindWindowEx(notify, IntPtr.Zero, "SysPager", null);
    IntPtr overflow = FindWindow("NotifyIconOverflowWindow", null);
    return new IntPtr[] { FindWindowEx(pager, IntPtr.Zero, "ToolbarWindow32", null),
                          FindWindowEx(overflow, IntPtr.Zero, "ToolbarWindow32", null) };
}
public static void Clean() { foreach (IntPtr tb in Toolbars()) Sweep(tb); }
'@
try { [SessionLights.Tray]::Clean() } catch {}

$tray = New-Object System.Windows.Forms.NotifyIcon
$script:trayIcons = @{}
function Get-DotIcon([string]$hex) {
    if (-not $script:trayIcons[$hex]) {
        $bmp = New-Object System.Drawing.Bitmap 16, 16
        $g = [System.Drawing.Graphics]::FromImage($bmp); $g.SmoothingMode = 'AntiAlias'
        $g.FillEllipse((New-Object System.Drawing.SolidBrush ([System.Drawing.ColorTranslator]::FromHtml($hex))), 2, 2, 12, 12)
        $g.DrawEllipse((New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(140, 0, 0, 0)), 1), 2, 2, 12, 12)
        $script:trayIcons[$hex] = [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
    }
    $script:trayIcons[$hex]
}
$script:trayColor = $null
function Update-Tray($n, [int]$total) {
    $hex = if ($n.waiting -gt 0) { $states.waiting.color } elseif ($n.busy -gt 0) { $states.busy.color } elseif ($total -gt 0) { $states.idle.color } else { '#9CA3AF' }
    if ($hex -ne $script:trayColor) { $tray.Icon = Get-DotIcon $hex; $script:trayColor = $hex }
    $tray.Text = $UiText.summary -f $n.busy, $n.waiting, $n.idle   # NotifyIcon caps this at 63 chars
}

function Show-Lights { $win.Show(); $win.Activate() | Out-Null; $pulseTimer.Start(); $cfg.hidden = $false; Save-Cfg }
function Hide-Lights { $win.Hide(); $pulseTimer.Stop(); $cfg.hidden = $true; Save-Cfg }
function Exit-Lights {
    $script:exiting = $true
    $timer.Stop(); $pulseTimer.Stop()
    $tray.Visible = $false; $tray.Dispose()
    $mutex.ReleaseMutex()
    $app.Shutdown()
}

$trayMenu = New-Object System.Windows.Forms.ContextMenuStrip
$tmToggle = $trayMenu.Items.Add($UiText.showWindow)
$tmHide = $trayMenu.Items.Add($UiText.hideNames)
$tmSound = $trayMenu.Items.Add($UiText.sound)
[void]$trayMenu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$tmExit = $trayMenu.Items.Add($UiText.exit)
$trayMenu.Add_Opening({
    $tmToggle.Text = if ($win.IsVisible) { $UiText.toTray } else { $UiText.showWindow }
    $tmHide.Checked = [bool]$cfg.hideNames; $tmSound.Checked = [bool]$cfg.sound
})
$tmToggle.Add_Click({ if ($win.IsVisible) { Hide-Lights } else { Show-Lights } })
$tmHide.Add_Click({ $cfg.hideNames = -not $cfg.hideNames; Save-Cfg; Update-View })
$tmSound.Add_Click({ $cfg.sound = -not $cfg.sound; Save-Cfg })
$tmExit.Add_Click({ Exit-Lights })
$tray.ContextMenuStrip = $trayMenu
$tray.Add_MouseClick({ param($s, $e) if ($e.Button -eq 'Left') { if ($win.IsVisible) { Hide-Lights } else { Show-Lights } } })
$tray.Icon = Get-DotIcon '#9CA3AF'; $tray.Text = 'Claude'
$tray.Visible = $true

$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromSeconds(2)   # alerts wait 4s anyway; 2s halves the polling cost
# Follows Claude: close after Claude has been gone for a minute (started again by the SessionStart hook).
$script:claudeGoneSince = $null
$script:tick = 0
$timer.Add_Tick({
    if ($quitEvent.WaitOne(0)) { Exit-Lights; return }
    try { Update-View } catch {}
    if ($script:noticeUntil) {
        if ([DateTime]::Now -ge $script:noticeUntil) { $script:noticeUntil = $null; $script:lastSig = $null }
        else { $summary.Text = $script:noticeText }
    }
    $script:tick++
    if ($script:tick % 60 -eq 0) { [void](Start-QuotaFetch) }
    if ($script:tick % 15 -eq 0) { try { Update-Quota } catch {}; try { Update-WorkStart } catch {} }
    elseif ($script:claudeFetch -and $script:claudeFetch.HasExited) { $script:claudeFetch = $null; try { Update-Quota; Show-ClaudeFetchResult } catch {} }
    # Every minute: compact the heap (incl. large strings from transcript reads) and hand free memory back.
    if ($script:tick % 30 -eq 0) {
        [System.Runtime.GCSettings]::LargeObjectHeapCompactionMode = 'CompactOnce'
        [GC]::Collect(); [GC]::WaitForPendingFinalizers(); [GC]::Collect()
        try { [void][SessionLights.Mem]::SetProcessWorkingSetSize([SessionLights.Mem]::GetCurrentProcess(), [IntPtr](-1), [IntPtr](-1)) } catch {}
        foreach ($k in @($script:aliveCache.Keys)) { if (([DateTime]::Now - $script:aliveCache[$k].at).TotalSeconds -gt 60) { $script:aliveCache.Remove($k) } }
    }
    # Process lookups are slow: every ~16s normally, every tick once Claude has gone.
    if ($script:tick % 8 -ne 0 -and -not $script:claudeGoneSince) { return }
    if (Get-Process -Name 'claude' -ErrorAction SilentlyContinue) { $script:claudeGoneSince = $null }
    elseif (-not $script:claudeGoneSince) { $script:claudeGoneSince = [DateTime]::Now }
    elseif (([DateTime]::Now - $script:claudeGoneSince).TotalSeconds -ge 60) { Exit-Lights }
})
$pulseTimer = New-Object System.Windows.Threading.DispatcherTimer
$pulseTimer.Interval = [TimeSpan]::FromMilliseconds(125)
$rootBorder = $win.FindName('Root')
$flashBase = [Windows.Media.ColorConverter]::ConvertFromString('#F59E0B')
$pulseTimer.Add_Tick({
    $o = Get-PulseOpacity; foreach ($d in $script:busyDots) { $d.Opacity = $o }
    # Flash newly waiting rows (and the window border) three times, then settle.
    $now = [DateTime]::Now; $any = $false
    foreach ($cell in @($script:flashRows)) {
        $until = $script:flashUntil[[int]$cell.Tag]
        if (-not $until -or $now -ge $until) {
            $cell.Background = [System.Windows.Media.Brushes]::Transparent
            $script:flashRows.Remove($cell); $script:flashUntil.Remove([int]$cell.Tag); continue
        }
        $any = $true
        $phase = ($flashSeconds - ($until - $now).TotalSeconds) / 0.8 * 2 * [math]::PI
        $alpha = [byte](110 * (0.5 - 0.5 * [math]::Cos($phase)))
        $cell.Background = New-Object System.Windows.Media.SolidColorBrush ([Windows.Media.Color]::FromArgb($alpha, $flashBase.R, $flashBase.G, $flashBase.B))
    }
    if ($any -ne $script:borderFlashing) {   # repaint the border only when the flash starts or ends
        $script:borderFlashing = $any
        $rootBorder.BorderBrush = if ($any) { New-Object System.Windows.Media.SolidColorBrush $flashBase } else { Get-Brush '#33FFFFFF' }
    }
})
$script:borderFlashing = $false
# Alt+F4 or a system close hides to the tray too; only Exit-Lights really quits.
$script:exiting = $false
$win.Add_Closing({ param($s, $e) if (-not $script:exiting) { $e.Cancel = $true; Hide-Lights } })

# Explicit shutdown so the app keeps running (tray only) while the window is hidden.
[System.Windows.Media.RenderOptions]::ProcessRenderMode = 'SoftwareOnly'   # tiny window; saves ~20MB vs. hardware rendering
$app = New-Object System.Windows.Application
$app.ShutdownMode = 'OnExplicitShutdown'
[void](Start-QuotaFetch); Update-View; try { Update-Quota } catch {}; try { Update-WorkStart } catch {}; $timer.Start()
if (-not $cfg.hidden) { $win.Show(); $pulseTimer.Start() }
$app.Run() | Out-Null
