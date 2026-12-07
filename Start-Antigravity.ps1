<#
  Start-Antigravity.ps1
  ---------------------------------------------------------------------------
  Launches Antigravity (Electron/VS Code fork + Go `language_server.exe`)
  with every network path pinned to a local HTTP proxy, so TUN mode is not
  needed.

  Why a wrapper is required (three independent egress paths):

    1. Chromium network stack  (renderer, webviews, marketplace, updater UI)
       -> honours `--proxy-server=<url>` on the command line.
    2. Go language server      (resources\bin\language_server.exe, the agent
       backend that talks to daily-cloudcode-pa.googleapis.com)
       -> honours HTTPS_PROXY / ALL_PROXY (net/http ProxyFromEnvironment)
          and the dedicated AGY_LLM_GATEWAY_PROXY_URL override.
    3. Electron main process   (Node net/tls, auto-updater, telemetry)
       -> honours HTTP_PROXY / HTTPS_PROXY environment variables.

  Env vars are inherited by every child process (language_server.exe,
  extension host, ripgrep sidecars), so setting them here covers all three.

  Usage:
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Start-Antigravity.ps1
    powershell ... -File .\Start-Antigravity.ps1 -Restart
    powershell ... -File .\Start-Antigravity.ps1 -ProxyUrl http://127.0.0.1:7890
    powershell ... -File .\Start-Antigravity.ps1 -InsecureTLS    # proxy MITMs TLS
    powershell ... -File .\Start-Antigravity.ps1 -Verify        # launch + prove egress
    powershell ... -File .\Start-Antigravity.ps1 -PatchSettings # persist http.proxy
    powershell ... -File .\Start-Antigravity.ps1 -UnpatchSettings

  -Quiet is what Start-Antigravity.vbs passes: no console output at all, log file
  only, and any user-facing message arrives as a tray balloon instead of a window.
#>
[CmdletBinding()]
param(
    [string] $ProxyUrl = 'http://127.0.0.1:10809',

    [string] $AppDir = (Join-Path $env:LOCALAPPDATA 'Programs\antigravity'),

    # No console output; notify through a tray balloon. Used by the .vbs entry.
    [switch] $Quiet,

    # Close a running instance first (needed because env vars are captured at
    # process creation; a live instance keeps the old, proxy-less environment).
    [switch] $Restart,

    # For proxies that terminate TLS (mitmproxy / some corporate middleboxes).
    # Sets AGY_PROXY_STRICT_SSL=false and passes --ignore-certificate-errors.
    [switch] $InsecureTLS,

    # Persist http.proxy into %APPDATA%\Antigravity\User\settings.json so the
    # extension host + marketplace keep the proxy even when launched another way.
    [switch] $PatchSettings,
    [switch] $UnpatchSettings,

    # After launching, sample TCP connections and prove traffic hits the proxy.
    [switch] $Verify,

    # Override only for testing against a throwaway settings file.
    [string] $SettingsPath = (Join-Path $env:APPDATA 'Antigravity\User\settings.json'),

    # Extra CLI args forwarded to Antigravity.exe (e.g. a folder to open).
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]] $ExtraArgs
)

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'

# ---------------------------------------------------------------- infrastructure
$ScriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$LogDir    = Join-Path $ScriptDir 'logs'
if (-not (Test-Path $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null }
$LogFile   = Join-Path $LogDir ('launch-{0}.log' -f (Get-Date -Format 'yyyyMMdd'))
$MarkerPath = Join-Path $LogDir '.running.json'

function Write-Log {
    param([string] $Message, [string] $Level = 'INFO')
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    if (-not $Quiet) { Write-Host $line }
    Add-Content -Path $LogFile -Value $line -Encoding UTF8
}

# Non-blocking user notification. In console mode it is just a line of text;
# in quiet mode (launched from the .vbs, no console) it is a tray balloon, so
# neither a stray console nor a modal dialog ever appears.
function Show-Toast {
    param(
        [string] $Title,
        [string] $Text,
        [ValidateSet('Info', 'Warning')] [string] $Kind = 'Info',
        [int] $TimeoutMs = 6000
    )
    if (-not $Quiet) {
        Write-Host ''
        Write-Host "$Title — $Text" -ForegroundColor $(if ($Kind -eq 'Warning') { 'Yellow' } else { 'Green' })
        return
    }
    try {
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing
        $ni = New-Object System.Windows.Forms.NotifyIcon
        $ni.Icon = if ($Kind -eq 'Warning') { [System.Drawing.SystemIcons]::Warning } else { [System.Drawing.SystemIcons]::Information }
        $ni.BalloonTipTitle = $Title
        $ni.BalloonTipText  = $Text
        $ni.Visible = $true
        $ni.ShowBalloonTip([Math]::Max(3000, $TimeoutMs))
        Start-Sleep -Milliseconds ([Math]::Min($TimeoutMs, 9000))
        $ni.Dispose()
    } catch {
        # A balloon that cannot be shown must never break the launch path.
    }
}

function Write-Fail {
    param([string] $Message, [int] $Code = 1)
    Write-Log $Message 'ERROR'
    Show-Toast -Title 'Antigravity 启动失败' -Text $Message -Kind Warning -TimeoutMs 12000
    exit $Code
}

# ------------------------------------------------------------------ 1. validate
$exe = Join-Path $AppDir 'Antigravity.exe'
if (-not (Test-Path $exe)) { Write-Fail "找不到 Antigravity.exe：$exe（用 -AppDir 指定安装目录）" }

$uri = $null
if (-not [Uri]::TryCreate($ProxyUrl, [UriKind]::Absolute, [ref]$uri)) {
    Write-Fail "代理地址格式不正确：$ProxyUrl（示例 http://127.0.0.1:10809）"
}
$scheme = $uri.Scheme.ToLowerInvariant()
if ($scheme -notin @('http', 'https', 'socks5')) {
    Write-Fail "不支持的代理协议：$scheme（http / https / socks5）"
}
$proxyHost = $uri.Host
$proxyPort = $uri.Port

# TCP reachability: fail fast instead of launching an app that cannot egress.
$tcpOk = $false
try {
    $client = New-Object System.Net.Sockets.TcpClient
    $iar = $client.BeginConnect($proxyHost, $proxyPort, $null, $null)
    if ($iar.AsyncWaitHandle.WaitOne(2000, $false)) {
        $client.EndConnect($iar)
        $tcpOk = $true
    }
    $client.Close()
} catch { $tcpOk = $false }

if (-not $tcpOk) {
    Write-Fail "代理端口不可达 ${proxyHost}:$proxyPort —— 先把代理软件打开（HTTP 入站端口 $proxyPort）"
}
Write-Log "代理端口可达 ${proxyHost}:$proxyPort ($scheme)"

# --------------------------------------------------- 2. settings.json (opt-in)

function Read-SettingsTable {
    param([string] $Path)
    $table = [ordered]@{}
    if (-not (Test-Path $Path)) { return $table }
    $raw = Get-Content -Path $Path -Raw -Encoding UTF8
    if ([string]::IsNullOrWhiteSpace($raw)) { return $table }
    # VS Code settings.json allows // comments; strip them before parsing.
    $stripped = [regex]::Replace($raw, '(?m)^\s*//.*$', '')
    $stripped = [regex]::Replace($stripped, '/\*[\s\S]*?\*/', '')
    try {
        $obj = $stripped | ConvertFrom-Json
        if ($obj) {
            foreach ($p in $obj.PSObject.Properties) { $table[$p.Name] = $p.Value }
        }
    } catch {
        throw "settings.json 无法解析（含注释或语法问题）：$Path"
    }
    return $table
}

if ($PatchSettings -or $UnpatchSettings) {
    $table = Read-SettingsTable -Path $settingsPath
    if (Test-Path $settingsPath) {
        $backup = '{0}.bak.{1}' -f $settingsPath, (Get-Date -Format 'yyyyMMdd-HHmmss')
        Copy-Item -Path $settingsPath -Destination $backup -Force
        Write-Log "已备份 settings.json -> $backup"
    }
    if ($PatchSettings) {
        $table['http.proxy']           = $ProxyUrl
        $table['http.proxySupport']    = 'override'
        $table['http.proxyStrictSSL']  = (-not $InsecureTLS)
        Write-Log "settings.json: http.proxy=$ProxyUrl proxyStrictSSL=$(-not $InsecureTLS)"
    }
    if ($UnpatchSettings) {
        foreach ($k in @('http.proxy', 'http.proxySupport', 'http.proxyStrictSSL')) {
            if ($table.Contains($k)) { $table.Remove($k) }
        }
        Write-Log 'settings.json: 已移除 http.proxy / proxySupport / proxyStrictSSL'
    }
    $dir = Split-Path -Parent $settingsPath
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $json = $table | ConvertTo-Json -Depth 20
    [System.IO.File]::WriteAllText($settingsPath, $json, (New-Object System.Text.UTF8Encoding($false)))
}

# ---------------------------------------------------- 3. environment for children
$envKeys = @('HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'http_proxy', 'https_proxy', 'all_proxy')
foreach ($k in $envKeys) { Set-Item -Path "Env:$k" -Value $ProxyUrl }

# Keep loopback / IPC / dev servers direct — the language server binds and
# talks to 127.0.0.1 host-bridge ports; proxying those breaks the app.
$noProxy = '127.0.0.1,localhost,::1,*.local,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16'
$env:NO_PROXY = $noProxy
$env:no_proxy = $noProxy

# The agent backend's own override: this is what previously forced TUN mode.
$env:AGY_LLM_GATEWAY_PROXY_URL = $ProxyUrl
if ($InsecureTLS) {
    $env:AGY_PROXY_STRICT_SSL = 'false'
    Write-Log 'AGY_PROXY_STRICT_SSL=false（TLS 将被代理中间人解密，仅用于自签 CA 代理）'
}
Write-Log "env: HTTP(S)_PROXY=$ProxyUrl  AGY_LLM_GATEWAY_PROXY_URL=$ProxyUrl"

# ------------------------------------------------------------- 4. single instance
$running = @(Get-Process -Name 'Antigravity' -ErrorAction SilentlyContinue)

# Marker written by the previous successful launch: it is the only reliable way
# to know whether the live instance inherited our proxy environment (a process
# env block cannot be read back from outside without native calls).
$marker = $null
if (Test-Path $MarkerPath) {
    try { $marker = (Get-Content -Path $MarkerPath -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { $marker = $null }
}
$alreadyProxied = $false
if ($marker -and $marker.proxy -eq $ProxyUrl) {
    $alreadyProxied = @($running | Where-Object { $_.Id -eq [int] $marker.pid }).Count -gt 0
}

if ($running.Count -gt 0 -and -not $Restart) {
    if ($alreadyProxied) {
        Write-Log "已有实例在运行且已走代理（PID $($marker.pid)），不重复启动"
        Show-Toast -Title 'Antigravity 已在运行' -Text "当前实例已通过 $ProxyUrl 出网，无需重复启动。" -TimeoutMs 3500
        exit 0
    }
    Write-Log "已有实例在运行（PID $($running[0].Id)），但不是本脚本启动的，没有代理环境" 'WARN'
    Show-Toast -Title '当前实例未走代理' -Text '先手动退出 Antigravity 再点一次图标，或运行 Start-Antigravity.bat -Restart 自动重启。' -Kind Warning -TimeoutMs 9000
    exit 0
}

if ($running.Count -gt 0) {
    Write-Log "关闭现有实例：$($running.Id -join ', ')"
    foreach ($p in $running) { try { $p.CloseMainWindow() | Out-Null } catch { } }
    $deadline = (Get-Date).AddSeconds(8)
    while ((Get-Date) -lt $deadline -and @(Get-Process -Name 'Antigravity' -ErrorAction SilentlyContinue).Count -gt 0) {
        Start-Sleep -Milliseconds 300
    }
    $left = @(Get-Process -Name 'Antigravity' -ErrorAction SilentlyContinue)
    foreach ($p in $left) { try { Stop-Process -Id $p.Id -Force -ErrorAction Stop } catch { } }
    # The language server is a detached child; it must die too or it keeps the
    # old (direct) sockets and the new app attaches to a proxy-less backend.
    Get-Process -Name 'language_server' -ErrorAction SilentlyContinue |
        ForEach-Object { try { Stop-Process -Id $_.Id -Force -ErrorAction Stop } catch { } }
    Start-Sleep -Milliseconds 800
    Write-Log '旧实例已退出'
}

# --------------------------------------------------------------- 5. build argv
$chromiumArgs = @(
    "--proxy-server=$ProxyUrl",
    # QUIC/HTTP3 is UDP and cannot traverse an HTTP CONNECT proxy; without this
    # the renderer silently falls back to direct UDP:443 and hangs.
    '--disable-quic'
)
if ($InsecureTLS) { $chromiumArgs += '--ignore-certificate-errors' }
if ($ExtraArgs)  { $chromiumArgs += $ExtraArgs }

Write-Log ("启动：{0} {1}" -f $exe, ($chromiumArgs -join ' '))
$proc = Start-Process -FilePath $exe -ArgumentList $chromiumArgs -WorkingDirectory $AppDir -PassThru
Write-Log "Antigravity PID=$($proc.Id)"

# Remember which proxy this instance inherited, so clicking the shortcut again
# can tell "already proxied" from "launched some other way".
[ordered]@{
    pid     = $proc.Id
    proxy   = $ProxyUrl
    started = (Get-Date).ToString('o')
} | ConvertTo-Json | Set-Content -Path $MarkerPath -Encoding UTF8

# ----------------------------------------------------------------- 6. verify
if ($Verify) {
    Write-Log '等待 8s 采样出站连接…'
    Start-Sleep -Seconds 8
    $names = @('Antigravity', 'language_server')
    $pids  = @(Get-Process -Name $names -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Id)
    $conns = @(Get-NetTCPConnection -State Established -ErrorAction SilentlyContinue |
               Where-Object { $pids -contains $_.OwningProcess })
    $viaProxy = @($conns | Where-Object { $_.RemotePort -eq $proxyPort -and ($_.RemoteAddress -in @('127.0.0.1', '::1')) })
    $direct   = @($conns | Where-Object { -not ($_.RemotePort -eq $proxyPort -and ($_.RemoteAddress -in @('127.0.0.1', '::1'))) -and $_.RemoteAddress -notmatch '^(127\.|::1|0\.0\.0\.0|::)' })

    if (-not $Quiet) {
        Write-Host ''
        Write-Host "== 通过代理的连接 ($($viaProxy.Count)) ==" -ForegroundColor Green
        $viaProxy | Select-Object @{n='进程';e={(Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue).ProcessName}},
                                  @{n='远端';e={"$($_.RemoteAddress):$($_.RemotePort)"}}, State |
            Format-Table -AutoSize | Out-String | Write-Host

        Write-Host "== 疑似直连的连接 ($($direct.Count)) ==" -ForegroundColor Yellow
        if ($direct.Count -eq 0) {
            Write-Host '  无（全部出站流量都走了代理）' -ForegroundColor Green
        } else {
            $direct | Select-Object @{n='进程';e={(Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue).ProcessName}},
                                     @{n='远端';e={"$($_.RemoteAddress):$($_.RemotePort)"}}, State |
                Format-Table -AutoSize | Out-String | Write-Host
        }
    }

    if ($viaProxy.Count -eq 0) {
        Write-Log '采样窗口内没有看到代理连接（应用可能还没发起请求），检查代理日志确认。' 'WARN'
    } else {
        Write-Log "验证通过：$($viaProxy.Count) 条连接进入 ${proxyHost}:$proxyPort，疑似直连 $($direct.Count) 条"
        if ($Quiet) {
            Show-Toast -Title 'Antigravity 已通过代理启动' -Text "代理连接 $($viaProxy.Count) 条，直连 $($direct.Count) 条。$ProxyUrl" -TimeoutMs 5000
        }
    }
}

if (-not $Quiet) {
    Write-Host ''
    Write-Host "Antigravity 已启动，全部流量经 $ProxyUrl（PID $($proc.Id)）" -ForegroundColor Green
    Write-Host "日志：$LogFile" -ForegroundColor DarkGray
}
