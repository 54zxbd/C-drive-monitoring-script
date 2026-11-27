# =====================================================================
# 暂停监控.ps1
# 暂停后台监控：禁用计划任务（不再定时运行），但保留脚本、基线和历史数据。
# 与「卸载」不同：不会删除任务，之后用 恢复监控.ps1 即可继续。
# 用法：powershell -NoProfile -ExecutionPolicy Bypass -File 暂停监控.ps1
# =====================================================================

$TaskName = 'C盘空间监控'
$schtasks = Join-Path $env:WINDIR 'System32\schtasks.exe'

# 先确认任务存在
& $schtasks /Query /TN $TaskName > $null 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-Host "未找到任务 [$TaskName]，可能尚未安装。" -ForegroundColor Yellow
    exit 0
}

& $schtasks /Change /TN $TaskName /DISABLE | Out-Null

if ($LASTEXITCODE -eq 0) {
    Write-Host "监控已暂停（任务已禁用）。" -ForegroundColor Green
    Write-Host "脚本、基线和历史记录均保留；运行 恢复监控.ps1 即可继续。"
} else {
    Write-Host "暂停未成功，退出码 $LASTEXITCODE（可能需要管理员权限）。" -ForegroundColor Red
    exit 1
}
