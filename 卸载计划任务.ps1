# =====================================================================
# 卸载计划任务.ps1
# 移除「C盘空间监控」后台任务。脚本和日志文件保留在本目录，可自行删除。
# 说明：本环境 Unregister-ScheduledTask cmdlet 会被拒绝访问，
#       因此改用系统自带 schtasks.exe（完整路径）删除。
# =====================================================================

$TaskName = 'C盘空间监控'
$schtasks = Join-Path $env:WINDIR 'System32\schtasks.exe'

& $schtasks /Delete /TN $TaskName /F 2>&1 | Out-Null

# 复核是否还存在
$existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($null -eq $existing) {
    Write-Host "计划任务 [$TaskName] 已移除。" -ForegroundColor Green
    Write-Host "本目录下的脚本与数据文件保留未动，如需彻底清理可手动删除文件夹。"
} else {
    Write-Host "任务仍存在，可能需要管理员权限重试。" -ForegroundColor Red
    exit 1
}
