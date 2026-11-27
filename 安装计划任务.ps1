# =====================================================================
# 安装计划任务.ps1
# 一次性注册后台任务：按指定间隔无窗口运行主监控脚本。
# 以当前用户身份、有限权限运行，不需要管理员权限。
# 用法：
#   powershell -NoProfile -ExecutionPolicy Bypass -File 安装计划任务.ps1
#   powershell ... -File 安装计划任务.ps1 -IntervalMinutes 30
# 启动链路：wscript.exe（无控制台）→ 运行监控.vbs → powershell 隐藏运行主脚本，
#           避免 PowerShell 控制台窗口闪现。
# 说明：部分环境 Register-ScheduledTask cmdlet 会被拒绝访问，故改用 schtasks.exe。
# =====================================================================

param(
    [int]$IntervalMinutes = 10,
    [string]$TaskName = 'C盘空间监控'
)

$RootDir    = Split-Path -Parent $MyInvocation.MyCommand.Path
$MainScript = Join-Path $RootDir 'C盘空间监控.ps1'
$VbsScript  = Join-Path $RootDir '运行监控.vbs'

if (-not (Test-Path -LiteralPath $MainScript)) {
    Write-Host "未找到主脚本：$MainScript" -ForegroundColor Red
    exit 1
}
if (-not (Test-Path -LiteralPath $VbsScript)) {
    Write-Host "未找到启动器：$VbsScript" -ForegroundColor Red
    exit 1
}
if ($IntervalMinutes -lt 1 -or $IntervalMinutes -gt 1440) {
    Write-Host "间隔需在 1~1440 分钟之间，当前：$IntervalMinutes" -ForegroundColor Red
    exit 1
}

$wscript  = Join-Path $env:WINDIR 'System32\wscript.exe'
$schtasks = Join-Path $env:WINDIR 'System32\schtasks.exe'

# wscript 无控制台，由 VBS 以隐藏窗口(0)拉起 PowerShell
$tr = "`"$wscript`" `"$VbsScript`""

& $schtasks /Create /TN $TaskName /TR $tr /SC MINUTE /MO $IntervalMinutes /F

if ($LASTEXITCODE -eq 0) {
    Write-Host "计划任务 [$TaskName] 已注册。" -ForegroundColor Green
    Write-Host "启动器  : $wscript `"$VbsScript`""
    Write-Host "主脚本  : $MainScript"
    Write-Host "触发方式: 每 $IntervalMinutes 分钟一次，无窗口后台运行。"
    Write-Host "查看位置: 任务计划程序 → 任务计划程序库 → $TaskName"
    Write-Host "提示    : 若仍看到窗口闪现，可改用 -IntervalMinutes 30 重跑本脚本。"
} else {
    Write-Host "注册失败，退出码 $LASTEXITCODE。" -ForegroundColor Red
    exit 1
}
