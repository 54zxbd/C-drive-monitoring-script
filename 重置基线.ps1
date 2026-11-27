# =====================================================================
# 重置基线.ps1
# 手动把监控基线更新为当前 C 盘剩余空间，并清除累计/骤降告警标记。
# 基线平时只在本脚本运行时改变，主脚本不会自动重算。
# =====================================================================

$RootDir  = Split-Path -Parent $MyInvocation.MyCommand.Path
$DataDir  = Join-Path $RootDir '数据'
$StateFile = Join-Path $DataDir 'state.json'

if (-not (Test-Path -LiteralPath $DataDir)) {
    New-Item -ItemType Directory -Path $DataDir -Force | Out-Null
}

$d = Get-PSDrive -Name 'C'
$freeGB = [math]::Round($d.Free / 1GB, 2)

$now = Get-Date
$tsNow = $now.ToString('yyyy-MM-dd HH:mm:ss')

# 基线、上次采样值、采样时间、快照时间一并对齐到当前；清除告警标记
$state = [ordered]@{
    BaselineFreeGB   = $freeGB
    LastFreeGB       = $freeGB
    LastAlertAAt     = $null
    LastAlertBAt     = $null
    LastSnapshotAt   = $tsNow
    LastSampleAt     = $tsNow
}

$json = $state | ConvertTo-Json -Depth 5
[IO.File]::WriteAllText($StateFile, $json, (New-Object System.Text.UTF8Encoding($false)))

Write-Host "基线已重置为当前 C 盘剩余空间：$freeGB GB" -ForegroundColor Green
Write-Host "状态文件：$StateFile"
