# =====================================================================
# C盘空间监控.ps1
# 只读监控 C 盘剩余空间：累计增长告警 + 骤降告警 + 按间隔目录快照
# 不删除、不移动、不修改系统文件、不联网，全部数据只写在本脚本所在目录的「数据」文件夹。
#
# 快速开始：
#   1. 把整个文件夹放到任意位置（不要放进 C 盘用户目录以外的受保护目录）
#   2. 运行 安装计划任务.ps1 → 注册后台任务（默认每 10 分钟采样一次）
#   3. 想看效果就手动跑一次：powershell -ExecutionPolicy Bypass -File 本脚本
#
# 换盘监控：把下方 $DriveLetter 改成 'D' 等目标盘符即可。
# 阈值 / 间隔 / 冷却集中在下方参数区，可直接修改。
# =====================================================================

# ---------------- 参数区（可按需要调整） ----------------
$ThresholdCumulativeGB = 5.0    # 规则A：相对基线累计新增占用 ≥ 此值(GB) 告警
$ThresholdDropGB       = 3.0    # 规则B：相邻两次采样剩余骤降 > 此值(GB) 告警
$CooldownMinutes       = 60     # 同类告警冷却时间（分钟）
$LongGapMinutes       = 60     # 距上次采样超过该时长(分钟)视为长间隔/重启：跳过骤降判定，累计告警附排查提示
$SnapshotIntervalHours = 2.5   # 目录快照间隔（小时）；本轮触发告警时立即补一次快照
$TrendMaxRows          = 5000   # trend.csv 行数兜底上限，超出截断最旧行
$SnapshotMaxRows       = 3000   # folder-snapshot.csv 行数兜底上限
$TrendRetentionDays    = 30     # trend.csv 保留天数，超期行自动删除
$SnapshotRetentionDays = 14     # folder-snapshot.csv 保留天数，超期行自动删除
$AlertLogMaxKB         = 2048  # alerts.log 最大体积(KB)，超出截断前半
$DriveLetter           = 'C'     # 要监控的盘符；只填字母，不带冒号

# ---------------- 路径 ----------------
$RootDir     = Split-Path -Parent $MyInvocation.MyCommand.Path
$DataDir     = Join-Path $RootDir '数据'
$TrendCsv    = Join-Path $DataDir 'trend.csv'
$AlertLog    = Join-Path $DataDir 'alerts.log'
$SnapshotCsv = Join-Path $DataDir 'folder-snapshot.csv'
$StateFile   = Join-Path $DataDir 'state.json'

# 快照要扫描的目录（只读）。可自行增删；不存在的目录会记成「目录不存在」，不会报错。
$SnapshotDirs = @(
    (Join-Path $env:USERPROFILE 'AppData\Local'),
    (Join-Path $env:USERPROFILE 'AppData\Roaming'),
    $env:ProgramFiles,
    ${env:ProgramFiles(x86)},
    (Join-Path $env:USERPROFILE 'Desktop'),
    (Join-Path $env:USERPROFILE 'Documents'),
    (Join-Path $env:USERPROFILE 'Downloads')
)

# ---------------- 基础工具 ----------------
function Ensure-Workspace {
    if (-not (Test-Path -LiteralPath $DataDir)) {
        New-Item -ItemType Directory -Path $DataDir -Force | Out-Null
    }
}

function Get-Utf8BomEncoding { New-Object System.Text.UTF8Encoding($true) }
function Get-Utf8NoBomEncoding { New-Object System.Text.UTF8Encoding($false) }

function Append-Utf8Line {
    param([string]$Path, [string]$Line)
    $enc = Get-Utf8BomEncoding
    $existing = ''
    if (Test-Path -LiteralPath $Path) {
        $existing = [IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    }
    [IO.File]::WriteAllText($Path, ($existing + $Line + "`r`n"), $enc)
}

# 整批一次性写入（先写临时文件再替换），避免读到半批数据，也避免逐行重写整个文件
function Write-Utf8LinesAtomic {
    param([string]$Path, [System.Collections.Generic.List[string]]$Lines)
    $enc = Get-Utf8BomEncoding
    $tmp = "$Path.tmp"
    [IO.File]::WriteAllLines($tmp, $Lines, $enc)
    try {
        Move-Item -LiteralPath $tmp -Destination $Path -Force -ErrorAction Stop
    } catch {
        # 只清理自己刚写的临时文件；用 .NET 删除，避免走回收站留下垃圾
        if (Test-Path -LiteralPath $tmp) { [IO.File]::Delete($tmp) }
        throw
    }
}

function Get-CurrentSpace {
    # 用 DriveInfo 直读，并校验读数：可用空间为 0 或总量为 0 视为读取失败，重试后再放弃。
    # 说明：Get-PSDrive 的 .Free 是缓存值，偶发返回 0，曾导致误报「剩余 0 GB」，故不再使用。
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            $di    = [System.IO.DriveInfo]::new("$($DriveLetter):")
            $free  = $di.AvailableFreeSpace
            $total = $di.TotalSize
            if ($free -gt 0 -and $total -gt 0) {
                $freeGB  = [math]::Round($free / 1GB, 2)
                $usedGB  = [math]::Round(($total - $free) / 1GB, 2)
                $freePct = [math]::Round($free / $total * 100, 1)
                return [pscustomobject]@{ FreeGB = $freeGB; UsedGB = $usedGB; FreePct = $freePct }
            }
        } catch { }
        if ($attempt -lt 3) { Start-Sleep -Milliseconds 800 }
    }
    return $null
}

function Read-State {
    if (Test-Path -LiteralPath $StateFile) {
        try {
            $json = [IO.File]::ReadAllText($StateFile, [System.Text.Encoding]::UTF8)
            if ($json) { return ($json | ConvertFrom-Json) }
        } catch { }
    }
    return $null
}

function Write-State {
    param($State)
    $json = $State | ConvertTo-Json -Depth 5
    [IO.File]::WriteAllText($StateFile, $json, (Get-Utf8NoBomEncoding))
}

function Set-StateProp {
    param($State, [string]$Name, $Value)
    if ($State.PSObject.Properties.Name -contains $Name) {
        $State.$Name = $Value
    } else {
        Add-Member -InputObject $State -NotePropertyName $Name -NotePropertyValue $Value
    }
}

function Test-Cooldown {
    param([string]$LastStr, [double]$Minutes)
    if ([string]::IsNullOrWhiteSpace($LastStr)) { return $true }
    try {
        $lastTime = [datetime]::Parse($LastStr)
        return ((Get-Date) - $lastTime).TotalMinutes -ge $Minutes
    } catch { return $true }
}

# ---------------- 日志与告警 ----------------
function Show-Popup {
    param([string]$Title, [string]$Message)
    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        $ni = New-Object System.Windows.Forms.NotifyIcon
        $ni.Icon = [System.Drawing.SystemIcons]::Information
        $ni.Visible = $true
        $ni.ShowBalloonTip(10000, $Title, $Message, [System.Windows.Forms.ToolTipIcon]::Info)
        Start-Sleep -Milliseconds 1500
        $ni.Dispose()
    } catch {
        # 后台非交互会话可能无法弹窗，忽略，以 alerts.log 为准
    }
}

function Write-Alert {
    param([string]$Rule, [string]$Message, [double]$FreeGB, [double]$CompareValue)
    $ts = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $line = "$ts [$Rule] $message"
    Append-Utf8Line -Path $AlertLog -Line $line
    Show-Popup -Title 'C盘空间预警' -Message $Message
}

function Rotate-Lines {
    param([string]$Path, [int]$MaxRows)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $lines = Get-Content -LiteralPath $Path -Encoding UTF8
    if ($lines.Count -gt $MaxRows) {
        $header = $lines[0]
        $keep = $lines[($lines.Count - $MaxRows)..($lines.Count - 1)]
        $out = @($header) + $keep
        [IO.File]::WriteAllLines($Path, $out, (Get-Utf8BomEncoding))
    }
}

function Rotate-AlertLog {
    if (-not (Test-Path -LiteralPath $AlertLog)) { return }
    $len = (Get-Item -LiteralPath $AlertLog).Length
    if ($len -gt ($AlertLogMaxKB * 1KB)) {
        $lines = Get-Content -LiteralPath $AlertLog -Encoding UTF8
        $half = [math]::Ceiling($lines.Count / 2)
        $keep = $lines[$half..($lines.Count - 1)]
        [IO.File]::WriteAllLines($AlertLog, $keep, (Get-Utf8BomEncoding))
    }
}

# 按时间保留期清理 CSV：保留表头，删除首列时间早于保留期的行；解析不出时间的行保留
function Remove-OldRows {
    param([string]$Path, [int]$RetentionDays)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $lines = Get-Content -LiteralPath $Path -Encoding UTF8
    if ($lines.Count -le 1) { return }
    $cutoff = (Get-Date).AddDays(-$RetentionDays)
    $kept = New-Object System.Collections.Generic.List[string]
    $kept.Add($lines[0])
    $dropped = 0
    for ($i = 1; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $first = ($line -split ',')[0]
        $parsed = $false
        try {
            $t = [datetime]::Parse($first)
            $parsed = $true
            if ($t -ge $cutoff) { $kept.Add($line) } else { $dropped++ }
        } catch { }
        if (-not $parsed) { $kept.Add($line) }
    }
    if ($dropped -gt 0) {
        [IO.File]::WriteAllLines($Path, $kept, (Get-Utf8BomEncoding))
    }
}

# ---------------- 目录快照 ----------------
function Invoke-Snapshot {
    $ts = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $lines = New-Object System.Collections.Generic.List[string]

    # 先把历史内容整体读入内存，最后一次性写回（整批原子写入，不会出现半批）
    if (Test-Path -LiteralPath $SnapshotCsv) {
        try {
            foreach ($l in [IO.File]::ReadAllLines($SnapshotCsv, [System.Text.Encoding]::UTF8)) {
                if (-not [string]::IsNullOrWhiteSpace($l)) { $lines.Add($l) }
            }
        } catch { }
    }
    if ($lines.Count -eq 0) { $lines.Add('时间,目录,大小GB,状态') }

    foreach ($dir in $SnapshotDirs) {
        if ([string]::IsNullOrWhiteSpace($dir)) {
            $lines.Add("$ts,`"(目录未配置)`",0,配置缺失")
            continue
        }
        if (-not (Test-Path -LiteralPath $dir)) {
            $lines.Add("$ts,`"$dir`",0,目录不存在")
            continue
        }
        $sum = $null
        try {
            $sum = (Get-ChildItem -LiteralPath $dir -File -Recurse -Force -ErrorAction SilentlyContinue |
                Measure-Object Length -Sum).Sum
        } catch { $sum = $null }
        if ($null -eq $sum) {
            $lines.Add("$ts,`"$dir`",0,扫描失败")
            continue
        }
        $sizeGB = [math]::Round($sum / 1GB, 2)
        $lines.Add("$ts,`"$dir`",$sizeGB,OK")
    }

    Write-Utf8LinesAtomic -Path $SnapshotCsv -Lines $lines
}

# ---------------- 主流程 ----------------
Ensure-Workspace
$now   = Get-Date
$tsNow = $now.ToString('yyyy-MM-dd HH:mm:ss')
$space = Get-CurrentSpace
$state = Read-State

# 读取空间失败：记一条日志并安全退出，不抛红中断
if ($null -eq $space) {
    Append-Utf8Line -Path $AlertLog -Line "$tsNow [读取失败] 无法读取 $DriveLetter 盘空间，本轮跳过（磁盘不可用或盘符异常）"
    Rotate-AlertLog
    return
}

# 首次运行：写入基线，本轮不告警
if ($null -eq $state -or -not ($state.PSObject.Properties.Name -contains 'BaselineFreeGB')) {
    $initState = [ordered]@{
        BaselineFreeGB   = $space.FreeGB
        LastFreeGB       = $space.FreeGB
        LastAlertAAt     = $null
        LastAlertBAt     = $null
        LastSnapshotAt   = $tsNow
        LastSampleAt     = $tsNow
    }
    Write-State -State $initState
    Append-Utf8Line -Path $TrendCsv -Line ("时间,剩余GB,已用GB,剩余%")
    Append-Utf8Line -Path $TrendCsv -Line ("$tsNow,$($space.FreeGB),$($space.UsedGB),$($space.FreePct)")
    Invoke-Snapshot
    Rotate-Lines -Path $TrendCsv -MaxRows $TrendMaxRows
    Rotate-Lines -Path $SnapshotCsv -MaxRows $SnapshotMaxRows
    return
}

$baseline = [double]$state.BaselineFreeGB
$lastFree = $space.FreeGB
if ($null -ne $state.LastFreeGB) { $lastFree = [double]$state.LastFreeGB }

# 判断是否为长间隔（暂停较久 / 重启后首次采样）
$longGap = $false
if (-not [string]::IsNullOrWhiteSpace($state.LastSampleAt)) {
    try {
        $gapMin = ((Get-Date) - [datetime]::Parse($state.LastSampleAt)).TotalMinutes
        if ($gapMin -gt $LongGapMinutes) { $longGap = $true }
    } catch { }
}

# 本轮是否需要补快照（告警触发时立即扫一次）
$forceSnapshot = $false

# 规则A：相对基线累计新增占用
$dropBaseline = [math]::Round($baseline - $space.FreeGB, 2)
if ($dropBaseline -ge $ThresholdCumulativeGB) {
    if (Test-Cooldown -LastStr $state.LastAlertAAt -Minutes $CooldownMinutes) {
        $msgA = "C盘剩余 $($space.FreeGB) GB，比基准（$baseline GB）多占用 $dropBaseline GB"
        if ($longGap) { $msgA += "；距上次采样较久，请留意是否刚下载了大文件或安装了大型软件" }
        Write-Alert -Rule '规则A-累计' -Message $msgA -FreeGB $space.FreeGB -CompareValue $dropBaseline
        $state.LastAlertAAt = $tsNow
        $forceSnapshot = $true
    }
}

# 规则B：相邻两次采样骤降（长间隔/重启后首次采样不判定骤降，避免把过夜累计下降误报为突发）
$dropLast = [math]::Round($lastFree - $space.FreeGB, 2)
if (-not $longGap -and $dropLast -gt $ThresholdDropGB) {
    if (Test-Cooldown -LastStr $state.LastAlertBAt -Minutes $CooldownMinutes) {
        Write-Alert -Rule '规则B-骤降' -Message "C盘剩余 $($space.FreeGB) GB，比上次采样（$lastFree GB）减少 $dropLast GB" -FreeGB $space.FreeGB -CompareValue $dropLast
        $state.LastAlertBAt = $tsNow
        $forceSnapshot = $true
    }
}

# 趋势记录
if (-not (Test-Path -LiteralPath $TrendCsv)) {
    Append-Utf8Line -Path $TrendCsv -Line '时间,剩余GB,已用GB,剩余%'
}
Append-Utf8Line -Path $TrendCsv -Line ("$tsNow,$($space.FreeGB),$($space.UsedGB),$($space.FreePct)")

# 快照门控：到间隔才扫；本轮触发过告警则立即补一次
$needSnapshot = $forceSnapshot
if (-not $needSnapshot) {
    $lastSnap = $null
    if (-not [string]::IsNullOrWhiteSpace($state.LastSnapshotAt)) {
        try { $lastSnap = [datetime]::Parse($state.LastSnapshotAt) } catch { }
    }
    if ($null -eq $lastSnap) {
        $needSnapshot = $true
    } else {
        $elapsedH = ((Get-Date) - $lastSnap).TotalHours
        if ($elapsedH -ge $SnapshotIntervalHours) { $needSnapshot = $true }
    }
}
if ($needSnapshot) {
    Invoke-Snapshot
    Set-StateProp -State $state -Name 'LastSnapshotAt' -Value $tsNow
}

# 更新状态并落盘（兼容旧状态文件缺少新字段的情况）
$state.LastFreeGB = $space.FreeGB
Set-StateProp -State $state -Name 'LastSampleAt' -Value $tsNow
Write-State -State $state

# 先按时间保留期清理，再按行数兜底轮转；告警日志按体积截断
Remove-OldRows -Path $TrendCsv -RetentionDays $TrendRetentionDays
Remove-OldRows -Path $SnapshotCsv -RetentionDays $SnapshotRetentionDays
Rotate-Lines -Path $TrendCsv -MaxRows $TrendMaxRows
Rotate-Lines -Path $SnapshotCsv -MaxRows $SnapshotMaxRows
Rotate-AlertLog
