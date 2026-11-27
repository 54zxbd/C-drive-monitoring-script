# =====================================================================
# 清理缓存.ps1（可选模块，默认不删任何东西）
#
# 安全原则：本脚本默认只做监控。除自己目录下的「数据」文件夹外，
#           它不会删除任何非本脚本产生的文件。
#           只有在 $CleanItems 里被明确写出来的「路径 + 文件名模式」才会被删，
#           清单为空时它只是记一行日志然后退出。
#
# 想清理某类缓存时，把下面的示例取消注释、改成你自己的路径，并确认无误后再装计划任务。
# 正在被占用的文件会跳过并记日志，不强行解锁。
# 用法：powershell -NoProfile -ExecutionPolicy Bypass -File 清理缓存.ps1
# =====================================================================

# ---------------- 参数区 ----------------
$MinAgeMinutes = 30     # 最近 N 分钟内写过的文件一律不动（防止删到正在写的文件）
$LogMaxKB      = 1024   # 清理日志体积上限(KB)
$DriveLetter   = 'C'    # 用于计算释放前后可用空间的盘符

# ---------------- 清理清单（默认为空） ----------------
$CleanItems = @(
    # 示例：删某软件自动更新留下的旧安装包（保留 7 天）
    # [pscustomobject]@{
    #     名称       = '某软件旧安装包'
    #     路径       = Join-Path $env:LOCALAPPDATA 'SomeApp\updates'
    #     文件名模式 = '*.exe'      # 支持通配符，只匹配文件名
    #     保留最新   = 0            # 永远保留最新的 N 个（0 = 不按个数保留）
    #     保留天数   = 7            # 其余超过 N 天才删
    #     清空空目录 = $true        # 删完后清掉因此变空的子目录
    # },
    # 示例：某日志轮转目录，永远保留最新 2 个，其余超过 1 天才删
    # [pscustomobject]@{
    #     名称       = '某软件轮转日志'
    #     路径       = Join-Path $env:LOCALAPPDATA 'SomeApp\logs'
    #     文件名模式 = 'app_*.log'
    #     保留最新   = 2
    #     保留天数   = 1
    #     清空空目录 = $false
    # }
)

# ---------------- 路径 ----------------
$RootDir  = Split-Path -Parent $MyInvocation.MyCommand.Path
$DataDir  = Join-Path $RootDir '数据'
$LogFile  = Join-Path $DataDir '清理.log'

function Write-CleanLog {
    param([string]$Text)
    if (-not (Test-Path -LiteralPath $DataDir)) {
        New-Item -ItemType Directory -Path $DataDir -Force | Out-Null
    }
    $ts = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $enc = New-Object System.Text.UTF8Encoding($true)
    if (Test-Path -LiteralPath $LogFile) {
        $len = (Get-Item -LiteralPath $LogFile).Length
        if ($len -gt ($LogMaxKB * 1KB)) {
            $lines = Get-Content -LiteralPath $LogFile -Encoding UTF8
            $half = [math]::Ceiling($lines.Count / 2)
            $keep = $lines[$half..($lines.Count - 1)]
            [IO.File]::WriteAllLines($LogFile, $keep, $enc)
        }
    }
    $existing = ''
    if (Test-Path -LiteralPath $LogFile) {
        $existing = [IO.File]::ReadAllText($LogFile, [System.Text.Encoding]::UTF8)
    }
    [IO.File]::WriteAllText($LogFile, ($existing + "$ts $Text" + "`r`n"), $enc)
}

# 清单为空 = 明确不清理，直接退出，避免空跑甚至误伤
if ($CleanItems.Count -eq 0) {
    Write-CleanLog '清理清单为空，本轮未做任何删除。要启用清理，请在脚本顶部 $CleanItems 中添加条目。'
    exit 0
}

$startFreeMB = [math]::Round(([System.IO.DriveInfo]::new($DriveLetter + ':')).AvailableFreeSpace / 1MB, 0)
Write-CleanLog "===== 本轮清理开始，$DriveLetter 盘可用 $([math]::Round($startFreeMB/1024,2)) GB ====="

$now     = Get-Date
$minAge  = $now.AddMinutes(-$MinAgeMinutes)
$totalMB = 0
$deleted = 0
$skipped = 0

foreach ($item in $CleanItems) {
    $dir = $item.路径
    if ([string]::IsNullOrWhiteSpace($dir) -or -not (Test-Path -LiteralPath $dir)) {
        Write-CleanLog "[$($item.名称)] 目录不存在，跳过"
        continue
    }

    $files = Get-ChildItem -LiteralPath $dir -File -Recurse -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -like $item.文件名模式 } |
        Sort-Object LastWriteTime -Descending

    $keepNames = @()
    if ($item.保留最新 -gt 0) {
        $keepNames = @($files | Select-Object -First $item.保留最新 | ForEach-Object { $_.FullName })
    }
    $cut = $now.AddDays(-$item.保留天数)

    foreach ($f in $files) {
        if ($keepNames -contains $f.FullName) { continue }
        if ($f.LastWriteTime -gt $minAge) { $skipped++; continue }
        if ($f.LastWriteTime -ge $cut) { continue }
        $mb = [math]::Round($f.Length / 1MB, 0)
        try {
            # 用 .NET 直接删除，绕过回收站：走 Remove-Item 在部分环境会进回收站，空间并不会真正释放
            [IO.File]::Delete($f.FullName)
            $totalMB += $mb
            $deleted++
            Write-CleanLog "[$($item.名称)] 删除 $($f.Name)（$mb MB）"
        } catch {
            $skipped++
            Write-CleanLog "[$($item.名称)] 跳过 $($f.Name)（被占用或无权限）"
        }
    }

    if ($item.清空空目录) {
        Get-ChildItem -LiteralPath $dir -Directory -Force -ErrorAction SilentlyContinue | ForEach-Object {
            $left = @(Get-ChildItem -LiteralPath $_.FullName -File -Recurse -Force -ErrorAction SilentlyContinue)
            if ($left.Count -eq 0) {
                try {
                    [IO.Directory]::Delete($_.FullName, $true)
                    Write-CleanLog "[$($item.名称)] 清空空目录 $($_.Name)"
                } catch { }
            }
        }
    }
}

$endFreeMB = [math]::Round(([System.IO.DriveInfo]::new($DriveLetter + ':')).AvailableFreeSpace / 1MB, 0)
Write-CleanLog ("本轮删除 $deleted 个文件、跳过 $skipped 个；文件体积合计 " + [math]::Round($totalMB/1024,2) + " GB；可用空间 " + [math]::Round($startFreeMB/1024,2) + " GB -> " + [math]::Round($endFreeMB/1024,2) + " GB")
