$ScriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$TargetBat = Join-Path $ScriptRoot "Start-AITokenTracker.bat"
$DesktopDir = [Environment]::GetFolderPath("Desktop")
$ShortcutPath = Join-Path $DesktopDir "AI Token 消耗统计中心.lnk"

$WshShell = New-Object -ComObject WScript.Shell
$Shortcut = $WshShell.CreateShortcut($ShortcutPath)
$Shortcut.TargetPath = $TargetBat
$Shortcut.WorkingDirectory = $ScriptRoot
$Shortcut.Description = "统计本地各种 AI 工具与模型的 Token 消耗及费用"
$Shortcut.IconLocation = "$env:SystemRoot\System32\shell32.dll,21"
$Shortcut.Save()

Write-Host "已成功在桌面创建快捷方式: $ShortcutPath" -ForegroundColor Green
