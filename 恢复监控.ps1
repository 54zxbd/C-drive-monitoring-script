# =====================================================================
# 恢复监控.ps1
# 恢复被暂停的后台监控：重新启用计划任务，按原间隔继续运行。
# 基线和历史记录沿用暂停前的状态，不会重新计基线。
# 用法：powershell -NoProfile -ExecutionPolicy Bypass -File 恢复监控.ps1
# =====================================================================

$TaskName = 'C盘空间监控'
$schtasks = Join-Path $env:WINDIR 'System32\schtasks.exe'

& $schtasks /Query /TN $TaskName > $null 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-Host "未找到任务 [$TaskName]，请先运行 安装计划任务.ps1。" -ForegroundColor Yellow
    exit 1
}

& $schtasks /Change /TN $TaskName /ENABLE | Out-Null

if ($LASTEXITCODE -eq 0) {
    Write-Host "监控已恢复（任务已启用）。" -ForegroundColor Green
    Write-Host "沿用原有基线和历史记录，继续按原间隔采样。"
} else {
    Write-Host "恢复未成功，退出码 $LASTEXITCODE（可能需要管理员权限）。" -ForegroundColor Red
    exit 1
}
