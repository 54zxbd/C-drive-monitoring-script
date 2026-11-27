# =====================================================================
# 安装清理任务.ps1
# 注册每天定时执行的缓存清理任务（默认 12:30），与监控任务是两个独立任务。
# 用法：
#   powershell -NoProfile -ExecutionPolicy Bypass -File 安装清理任务.ps1
#   powershell ... -File 安装清理任务.ps1 -Time 03:00
# =====================================================================

param(
    [string]$Time = '12:30',
    [string]$TaskName = 'C盘缓存清理'
)

$RootDir   = Split-Path -Parent $MyInvocation.MyCommand.Path
$CleanScript = Join-Path $RootDir '清理缓存.ps1'
$VbsScript   = Join-Path $RootDir '运行清理.vbs'

if (-not (Test-Path -LiteralPath $CleanScript)) {
    Write-Host "未找到清理脚本：$CleanScript" -ForegroundColor Red
    exit 1
}
if (-not (Test-Path -LiteralPath $VbsScript)) {
    Write-Host "未找到启动器：$VbsScript" -ForegroundColor Red
    exit 1
}
if ($Time -notmatch '^\d{1,2}:\d{2}$') {
    Write-Host "时间格式应为 HH:mm，例如 12:30，当前：$Time" -ForegroundColor Red
    exit 1
}

$wscript  = Join-Path $env:WINDIR 'System32\wscript.exe'
$schtasks = Join-Path $env:WINDIR 'System32\schtasks.exe'
$tr = "`"$wscript`" `"$VbsScript`""

& $schtasks /Create /TN $TaskName /TR $tr /SC DAILY /ST $Time /F

if ($LASTEXITCODE -eq 0) {
    Write-Host "计划任务 [$TaskName] 已注册，每天 $Time 执行一次。" -ForegroundColor Green
    Write-Host "启动器: $wscript `"$VbsScript`""
    Write-Host "清理项: 在 清理缓存.ps1 顶部的 `$CleanItems 里增删（默认为空，即不删除任何文件）"
} else {
    Write-Host "注册失败，退出码 $LASTEXITCODE。" -ForegroundColor Red
    exit 1
}
