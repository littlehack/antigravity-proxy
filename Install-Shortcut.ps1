<#
  Install-Shortcut.ps1
  ---------------------------------------------------------------------------
  Creates "Antigravity (Proxy)" shortcuts on the Desktop and in the Start Menu.

  Default target is Start-Antigravity.vbs (wscript, GUI subsystem): no console
  window appears at all. Use -Console to point the shortcut at the .bat instead,
  which keeps a window for diagnostics.

  Run once:
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-Shortcut.ps1
    powershell ... -File .\Install-Shortcut.ps1 -Console
    powershell ... -File .\Install-Shortcut.ps1 -Remove
#>
[CmdletBinding()]
param(
    [switch] $Remove,
    [switch] $Console,
    [string] $Name = 'Antigravity (Proxy)'
)

$ErrorActionPreference = 'Stop'

$ScriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$vbs       = Join-Path $ScriptDir 'Start-Antigravity.vbs'
$bat       = Join-Path $ScriptDir 'Start-Antigravity.bat'
$exe       = Join-Path $env:LOCALAPPDATA 'Programs\antigravity\Antigravity.exe'

$entry = if ($Console) { $bat } else { $vbs }
if (-not $Remove -and -not (Test-Path $entry)) { throw "缺少启动入口：$entry" }

$targets = @(
    (Join-Path ([Environment]::GetFolderPath('Desktop'))  "$Name.lnk"),
    (Join-Path ([Environment]::GetFolderPath('Programs')) "$Name.lnk")
)

$shell = New-Object -ComObject WScript.Shell

foreach ($lnkPath in $targets) {
    if ($Remove) {
        if (Test-Path $lnkPath) { Remove-Item $lnkPath -Force; Write-Host "已删除 $lnkPath" }
        continue
    }

    $lnk = $shell.CreateShortcut($lnkPath)
    if ($Console) {
        # Console variant: the bat runs in a visible window, style 7 minimizes it.
        $lnk.TargetPath       = $bat
        $lnk.WindowStyle      = 7
    } else {
        # Console-free variant: hand the .vbs to wscript explicitly so the
        # association cannot pick cscript (which would allocate a console).
        $lnk.TargetPath       = Join-Path $env:SystemRoot 'System32\wscript.exe'
        $lnk.Arguments        = '"' + $vbs + '"'
        $lnk.WindowStyle      = 1
    }
    $lnk.WorkingDirectory = $ScriptDir
    $lnk.Description      = 'Launch Antigravity through the local HTTP proxy (no TUN, no console)'
    if (Test-Path $exe) { $lnk.IconLocation = "$exe,0" }
    $lnk.Save()
    Write-Host "已创建 $lnkPath  ->  $(Split-Path $lnk.TargetPath -Leaf)"
}

Write-Host ''
Write-Host '完成。之后从桌面/开始菜单点 "Antigravity (Proxy)" 即可，无控制台窗口，代理配置每次启动自动注入。' -ForegroundColor Green
if (-not $Console) { Write-Host '需要看诊断输出时用 Start-Antigravity.bat -Verify。' -ForegroundColor DarkGray }
