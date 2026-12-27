$ErrorActionPreference = 'Stop'
$utf8 = [Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = $utf8
$stdin = [Console]::OpenStandardInput()
$stdout = [Console]::OpenStandardOutput()
$script:settings = @{}
$script:secret = ''
$script:secretId = $null
$script:pickId = $null
$script:pendingSync = $false
$script:pickItems = @()
$script:pickActions = @()
$script:nextId = 1

function Send-Frame($Object) {
    $bytes = $utf8.GetBytes(($Object | ConvertTo-Json -Depth 50 -Compress))
    $header = [Text.Encoding]::ASCII.GetBytes("Content-Length: $($bytes.Length)`r`n`r`n")
    $stdout.Write($header, 0, $header.Length)
    $stdout.Write($bytes, 0, $bytes.Length)
    $stdout.Flush()
}

function Send-Notify([string]$Message, [string]$Level = '') {
    $params = @{ message = $Message }
    if ($Level) { $params['level'] = $Level }
    Send-Frame @{ jsonrpc = '2.0'; method = 'winc/notify'; params = $params }
}

function Read-HeaderLine($Stream) {
    $ms = New-Object IO.MemoryStream
    $buf = New-Object byte[] 1
    while ($true) {
        $n = $Stream.Read($buf, 0, 1)
        if ($n -le 0) { return $null }
        if ($buf[0] -eq 10) { break }
        $ms.WriteByte($buf[0])
    }
    return $ms.ToArray()
}

function Read-Frame($Stream) {
    $len = -1
    while ($true) {
        $line = Read-HeaderLine $Stream
        if ($null -eq $line) { return $null }
        $text = [Text.Encoding]::ASCII.GetString($line).TrimEnd("`r")
        if ($text -eq '') { if ($len -ge 0) { break }; continue }
        if ($text -match '^Content-Length:\s*(\d+)\s*$') { $len = [int]$Matches[1] }
    }
    if ($len -le 0 -or $len -gt 4194304) { return $null }
    $body = New-Object byte[] $len
    $offset = 0
    while ($offset -lt $len) {
        $n = $Stream.Read($body, $offset, $len - $offset)
        if ($n -le 0) { return $null }
        $offset += $n
    }
    return ($utf8.GetString($body) | ConvertFrom-Json)
}

function Get-StateDir {
    if ($env:DAV_SYNC_TEST_STATE) { return $env:DAV_SYNC_TEST_STATE }
    return Join-Path ([Environment]::GetEnvironmentVariable('LOCALAPPDATA')) 'zitann.webdav'
}

function Get-PendingScopes {
    $state = Get-StateDir
    $result = [Collections.Generic.List[string]]::new()
    if (Test-Path -LiteralPath $state) {
        foreach ($file in Get-ChildItem -LiteralPath $state -Recurse -Filter 'pending-*.json' -ErrorAction SilentlyContinue) {
            $scope = $file.BaseName.Substring(8)
            if (($scope -eq 'settings' -or $scope -eq 'plugins') -and -not $result.Contains($scope)) { $result.Add($scope) }
        }
    }
    $ordered = @()
    foreach ($s in 'settings', 'plugins') { if ($result.Contains($s)) { $ordered += $s } }
    return $ordered
}

function Get-Label([string]$Scope) { if ($Scope -eq 'settings') { return '设置' } else { return '插件' } }

function Get-Setting([string]$Key) {
    $s = $script:settings
    if ($null -eq $s) { return $null }
    if ($s -is [Collections.IDictionary]) {
        if ($s.Contains($Key)) { return $s[$Key] }
        return $null
    }
    $p = $s.PSObject.Properties[$Key]
    if ($p) { return $p.Value }
    return $null
}

function Invoke-SyncScript([string]$Action, [string]$Scope = 'settings') {
    $ErrorActionPreference = 'Continue'
    [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
    $script = Join-Path $PSScriptRoot 'sync.ps1'
    $out = & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $script -Action $Action -Scope $Scope 2>$null
    $text = (($out | ForEach-Object { [string]$_ }) -join "`n").Trim()
    if (-not $text) { $text = '同步未产生输出。' }
    return ($text -replace "`r?`n", ' ')
}

function Request-Sync {
    $script:pendingSync = $true
    $script:secretId = $script:nextId++
    Send-Frame @{ jsonrpc = '2.0'; id = $script:secretId; method = 'winc/getSecret'; params = @{ key = 'password' } }
}

function Invoke-SyncNow {
    $env:DAV_SYNC_URL = [string](Get-Setting 'url')
    $env:DAV_SYNC_USER = [string](Get-Setting 'username')
    $env:DAV_SYNC_PASSWORD = $script:secret
    $env:DAV_SYNC_SETTINGS = if (Get-Setting 'syncSettings') { 'true' } else { 'false' }
    $env:DAV_SYNC_PLUGINS = if (Get-Setting 'syncPlugins') { 'true' } else { 'false' }
    $message = Invoke-SyncScript 'Sync'
    $scopes = @(Get-PendingScopes)
    if ($scopes.Count -eq 0) {
        Send-Notify $message
        return
    }
    $items = @()
    $actions = @()
    foreach ($scope in $scopes) {
        $label = Get-Label $scope
        $items += @{ label = "$label：保留本地（下次同步上传）" }
        $actions += @{ action = 'KeepLocal'; scope = $scope }
        $items += @{ label = "$label：采用远端（重启 Winc 生效）" }
        $actions += @{ action = 'Restore'; scope = $scope }
    }
    $script:pickItems = $items
    $script:pickActions = $actions
    $script:pickId = $script:nextId++
    Send-Frame @{ jsonrpc = '2.0'; id = $script:pickId; method = 'winc/showPick'; params = @{ title = '处理同步冲突'; items = $items } }
}

function Handle-PickResponse($Msg) {
    $script:pickId = $null
    if ($Msg.error) {
        $code = [int]$Msg.error.code
        if ($code -eq -32004) { Send-Notify '检测到冲突，请再次点击「立即同步」以选择处理方式。' }
        elseif ($code -ne -32800) { Send-Notify "无法弹出选择窗口：$($Msg.error.message)" 'error' }
        return
    }
    $idx = $Msg.result.index
    if ($null -eq $idx -or $idx -lt 0 -or $idx -ge $script:pickActions.Count) { return }
    $chosen = $script:pickActions[$idx]
    Send-Notify (Invoke-SyncScript $chosen.action $chosen.scope)
}

while ($null -ne ($msg = Read-Frame $stdin)) {
    if ($null -ne $msg.id -and $null -eq $msg.method) {
        if ($null -ne $script:secretId -and $msg.id -eq $script:secretId) {
            $script:secretId = $null
            $val = ''
            if ($null -ne $msg.result) {
                if ($msg.result -is [string]) {
                    $val = [string]$msg.result
                } elseif ($msg.result.PSObject.Properties['value']) {
                    if ($null -ne $msg.result.value) { $val = [string]$msg.result.value }
                }
            }
            $script:secret = $val
            if ($script:pendingSync) {
                $script:pendingSync = $false
                Invoke-SyncNow
            }
            continue
        }
        if ($null -ne $script:pickId -and $msg.id -eq $script:pickId) {
            Handle-PickResponse $msg
            continue
        }
        continue
    }
    if ($null -eq $msg.method) { continue }
    switch ($msg.method) {
        'winc/initialize' {
            if ($msg.params -and $msg.params.settings) { $script:settings = $msg.params.settings }
        }
        'winc/settingsChanged' {
            if ($msg.params -and $msg.params.settings) { $script:settings = $msg.params.settings }
        }
        'winc/action' {
            if ($msg.params -and $msg.params.action -eq 'sync') { Request-Sync }
        }
        'winc/exit' { exit 0 }
        default {
            if ($null -ne $msg.id) { Send-Frame @{ jsonrpc = '2.0'; id = $msg.id; result = $null } }
        }
    }
}
