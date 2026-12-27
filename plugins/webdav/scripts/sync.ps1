param(
    [ValidateSet('Sync','Restore','KeepLocal')][string]$Action = 'Sync',
    [ValidateSet('settings','plugins')][string]$Scope = 'settings'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem

# 测试时可通过环境变量隔离配置与状态目录
$root = if ($env:DAV_SYNC_TEST_ROOT) { $env:DAV_SYNC_TEST_ROOT } else { Join-Path ([Environment]::GetEnvironmentVariable('APPDATA')) 'winc' }
$state = if ($env:DAV_SYNC_TEST_STATE) { $env:DAV_SYNC_TEST_STATE } else { Join-Path ([Environment]::GetEnvironmentVariable('LOCALAPPDATA')) 'zitann.webdav' }
$maxPacked = 100MB
$maxExpanded = 300MB
$maxEntries = 20000
$self = 'zitann.webdav'
$portable = @{
    editor = 'font size fontLigatures tabWidth autoSave restoreFolder defaultLanguage dropFolder wordWrap wholeLines minimap markUnsavedChanges inlineDiagnostics bracketPairGuides smoothCaretMovement closeTabOnDoubleClick renameOnTabClick'
    ui = 'size fontWeight titleBarStyle'; tree = 'previewOnClick'; markdown = 'strictLineBreaks textWidth fitTablesToTextWidth'
    terminal = 'enabled size cursorStyle startFolder'; git = 'enabled confirmPush'; remote = 'enabled'
    keyboard = 'keymap'; format = 'onSave fixOnSave'; files = 'trimTrailingWhitespace'; lsp = 'enabled autoStart'
}
$strongETag = '^["][\x21\x23-\x7e]*["]$'

function Read-Object($Path) {
    $value = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($value -isnot [pscustomobject]) { throw '配置文件格式无效（应为 JSON 对象）。' }
    return $value
}

function Get-Property($Object, $Name) {
    if ($null -ne $Object -and $Object -is [pscustomobject]) {
        $Object.PSObject.Properties[$Name]
    }
}

function Set-Property($Object, $Name, $Value) {
    Add-Member -InputObject $Object -NotePropertyName $Name -NotePropertyValue $Value -Force
}

function Write-Object($Value, $Path) {
    [IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 100), [Text.UTF8Encoding]::new($false))
}

function Assert-Plain($Path) {
    $item = Get-Item -LiteralPath $Path -Force
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw '同步目录中不支持符号链接或目录联接。' }
    return $item
}

function Test-PluginId($Id) {
    return $Id -cmatch '^[a-z0-9_-]+(\.[a-z0-9_-]+)+$' -and $Id -ne $self
}

function Copy-Limited($Source, $Target, [long]$Limit) {
    $buffer = New-Object byte[] 65536
    $total = 0L
    while (($n = $Source.Read($buffer, 0, $buffer.Length)) -gt 0) {
        $total += $n
        if ($total -gt $Limit) { throw '快照超过大小或解压限制。' }
        $Target.Write($buffer, 0, $n)
    }
    return $total
}

function Expand-Snapshot($Path, $Stage) {
    $item = Assert-Plain $Path
    if ($item.Length -gt $maxPacked) { throw '压缩快照超过 100 MiB 限制。' }
    $zip = [IO.Compression.ZipFile]::OpenRead($item.FullName)
    try {
        if ($zip.Entries.Count -gt $maxEntries) { throw '快照内文件数量超过限制。' }
        $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $total = 0L
        foreach ($entry in $zip.Entries) {
            $name = $entry.FullName
            if ($name -cne 'snapshot.json') {
                $parts = $name.Split('/')
                if ($parts.Count -lt 3 -or $parts[0] -cne 'plugins' -or -not (Test-PluginId $parts[1])) { throw '快照包含非法路径。' }
                foreach ($part in $parts) {
                    if (-not $part -or $part -match '[<>:"\\|?*\x00-\x1f]|[. ]$|^(CON|PRN|AUX|NUL|COM[1-9\u00b9\u00b2\u00b3]|LPT[1-9\u00b9\u00b2\u00b3])(?:\.|$)') {
                        throw '快照包含无效的 Windows 路径。'
                    }
                }
            }
            if (-not $names.Add($name)) { throw '快照包含重复文件。' }
            $limit = if ($name -ceq 'snapshot.json') { 1MB } else { $maxExpanded - $total }
            if ($entry.Length -gt $limit -or $entry.Length -gt ($maxExpanded - $total)) { throw '快照解压大小超过限制。' }
            $target = Join-Path $Stage $name
            $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
            $stream = $entry.Open()
            try {
                $file = [IO.File]::Open($target, [IO.FileMode]::CreateNew)
                try { $total += Copy-Limited $stream $file ([Math]::Min([long]$limit, $maxExpanded - $total)) }
                finally { $file.Dispose() }
            } finally { $stream.Dispose() }
        }
    } finally { $zip.Dispose() }
    $metadata = Read-Object (Join-Path $Stage 'snapshot.json')
    if ($metadata.format -ne 1 -or $metadata.settings -isnot [pscustomobject] -or $metadata.active -isnot [pscustomobject]) { throw '快照格式不受支持。' }
    $pluginStage = Join-Path $Stage 'plugins'
    $null = [IO.Directory]::CreateDirectory($pluginStage)
    foreach ($dir in Get-ChildItem -LiteralPath $pluginStage -Directory) {
        $manifest = Read-Object (Join-Path $dir.FullName 'plugin.json')
        $flag = Get-Property $metadata.active $dir.Name
        if ($manifest.id -cne $dir.Name -or -not $flag -or $flag.Value -isnot [bool]) { throw '快照中的插件数据无效。' }
    }
    return $metadata
}

function Get-PortableConfig($Config) {
    $result = [pscustomobject]@{}
    foreach ($section in $portable.Keys) {
        $p = Get-Property $Config $section
        if (-not $p) { continue }
        $group = [pscustomobject]@{}
        foreach ($key in ($portable[$section] -split ' ')) {
            $v = Get-Property $p.Value $key
            if ($v -and ($v.Value -is [string] -or $v.Value -is [ValueType])) { Set-Property $group $key $v.Value }
        }
        Set-Property $result $section $group
    }
    foreach ($key in 'theme', 'darkTheme') {
        $p = Get-Property $Config $key
        if ($p -and $p.Value -is [string]) { Set-Property $result $key $p.Value }
    }
    return $result
}

function Get-DavFolder {
    $address = $env:DAV_SYNC_URL
    $uri = $null
    if (-not [Uri]::TryCreate($address, [UriKind]::Absolute, [ref]$uri) -or $uri.Scheme -ne 'https' -or
        $uri.UserInfo -or $uri.Query -or $uri.Fragment) {
        throw '请填写有效的 HTTPS WebDAV 地址（不含账号密码、查询参数或片段）。'
    }
    return [Uri]::new($uri.AbsoluteUri.TrimEnd('/') + '/Winc/')
}

function Get-DavAuthHeader {
    $user = [string]$env:DAV_SYNC_USER
    $password = [string]$env:DAV_SYNC_PASSWORD
    if (($user -eq '') -ne ($password -eq '') -or $user.Contains(':')) { throw '请同时填写用户名和密码（或两者都留空）。' }
    if ($user -eq '') { return '' }
    $pair = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("${user}:$password"))
    return "Authorization: Basic $pair"
}

# 统一使用系统自带 curl 处理 WebDAV；返回 @{ Status = <int>; ETag = <string> }（ETag 仅保留强 ETag）
function Invoke-WebDav($Method, $Path, $Scope, $ETag, $Work) {
    $null = [IO.Directory]::CreateDirectory($Work)
    $auth = Get-DavAuthHeader
    $folder = Get-DavFolder
    $targetUri = if ($Method -eq 'MKCOL') { $folder } else { [Uri]::new($folder, "winc-$Scope-v1.zip") }
    $headers = Join-Path $Work 'headers'
    $configFile = Join-Path $Work 'curl.cfg'
    $body = if ($Method -eq 'GET') { $Path } else { Join-Path $Work 'empty' }
    if (Test-Path -LiteralPath $headers) { Remove-Item -LiteralPath $headers -Force }
    $cfgLines = [Collections.Generic.List[string]]::new()
    if ($auth) { $cfgLines.Add("header = ""$auth""") }
    if ($Method -eq 'PUT') {
        if ($ETag -eq '*') { $cfgLines.Add('header = "If-None-Match: *"') }
        elseif ($ETag) {
            $escaped = $ETag.Replace('\', '\\').Replace('"', '\"')
            $cfgLines.Add("header = ""If-Match: $escaped""")
        }
    }
    [IO.File]::WriteAllText($configFile, (($cfgLines -join "`n") + "`n"), [Text.UTF8Encoding]::new($false))
    $curlArgs = @(
        '-q', '--config', $configFile, '--silent', '--globoff',
        '--proto', '=https', '--max-time', '120', '--max-filesize', "$([long]$maxPacked)",
        '--request', $Method, '--dump-header', $headers, '--output', $body,
        '--write-out', '%{http_code}'
    )
    if ($Method -eq 'PUT') { $curlArgs += '--upload-file', $Path }
    $curlArgs += '--url', $targetUri.AbsoluteUri
    $statusText = & curl.exe @curlArgs
    if ($LASTEXITCODE -ne 0 -or -not $statusText) { throw '网络连接失败或服务器证书不受信任，请检查网络与 WebDAV 地址。' }
    $status = [int]($statusText | Select-Object -Last 1)
    $etagValue = ''
    if ($Method -eq 'GET' -and $status -eq 200) { $etagValue = Read-ETag $Work }
    if ($Method -eq 'GET' -and $status -eq 404) { return @{ Status = 404; ETag = '' } }
    if ($Method -eq 'GET' -and $status -eq 200) { return @{ Status = 200; ETag = $etagValue } }
    if ($Method -eq 'MKCOL' -and $status -in 201, 405) { return @{ Status = $status; ETag = '' } }
    if ($Method -eq 'PUT' -and $status -in 200, 201, 204) { return @{ Status = $status; ETag = '' } }
    if ($Method -eq 'PUT' -and $status -eq 412) { throw '远端快照在同步期间被修改，已中止以避免覆盖，请重新同步。' }
    throw "WebDAV 请求失败（HTTP $status），请检查地址、账号密码与目录写入权限。"
}

function Read-ETag($Work) {
    $headersPath = Join-Path $Work 'headers'
    if (-not (Test-Path -LiteralPath $headersPath)) { return '' }
    $text = Get-Content -LiteralPath $headersPath -Raw
    $match = [regex]::Match($text, '(?im)^ETag:[ \t]*("[\x21\x23-\x7e]*")[ \t]*\r?$')
    if ($match.Success -and $match.Groups[1].Value -cmatch $strongETag) { return $match.Groups[1].Value }
    return ''
}

function Get-TextHash([string]$Text) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text))).Replace('-', '') }
    finally { $sha.Dispose() }
}

function Get-PluginFiles($Directory, $Prefix) {
    foreach ($item in Get-ChildItem -LiteralPath $Directory -Force) {
        $null = Assert-Plain $item.FullName
        $name = "$Prefix/$($item.Name)"
        if ($item.PSIsContainer) { Get-PluginFiles $item.FullName $name }
        else { [pscustomobject]@{ Name = $name; Item = $item } }
    }
}

function New-Snapshot($Path, $Scope) {
    $config = Read-Object (Assert-Plain (Join-Path $root 'config.json')).FullName
    $settings = if ($Scope -eq 'settings') { Get-PortableConfig $config } else { [pscustomobject]@{} }
    $pluginOptions = Get-Property $config 'plugins'
    $active = if ($pluginOptions) { Get-Property $pluginOptions.Value 'active' }
    $enabled = [pscustomobject]@{}
    $plugins = Join-Path $root 'plugins'
    $zip = [IO.Compression.ZipFile]::Open($Path, 'Create')
    try {
        $count = 1
        $total = 0L
        if ($Scope -eq 'plugins' -and (Test-Path -LiteralPath $plugins)) {
            $null = Assert-Plain $plugins
            foreach ($dir in Get-ChildItem -LiteralPath $plugins -Directory -Force) {
                if (-not (Test-PluginId $dir.Name)) { continue }
                $null = Assert-Plain $dir.FullName
                $manifest = Read-Object (Assert-Plain (Join-Path $dir.FullName 'plugin.json')).FullName
                if ($manifest.id -cne $dir.Name) { throw '插件 ID 与目录名称不一致。' }
                $flag = if ($active) { Get-Property $active.Value $dir.Name }
                Set-Property $enabled $dir.Name ($null -ne $flag -and $flag.Value -is [bool] -and $flag.Value)
                foreach ($file in Get-PluginFiles $dir.FullName "plugins/$($dir.Name)") {
                    $count++
                    $total += $file.Item.Length
                    if ($total -gt $maxExpanded -or $count -gt $maxEntries) { throw '插件数量或体积超过快照限制。' }
                    $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $file.Item.FullName, $file.Name)
                }
            }
        }
        $entry = $zip.CreateEntry('snapshot.json')
        $metadata = @{ format = 1; settings = $settings; active = $enabled } | ConvertTo-Json -Depth 100
        $bytes = [Text.Encoding]::UTF8.GetBytes($metadata)
        if ($bytes.Length -gt 1MB -or ($total + $bytes.Length) -gt $maxExpanded) { throw '设置体积超过快照限制。' }
        $stream = $entry.Open()
        try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
    } finally { $zip.Dispose() }
    if ((Get-Item -LiteralPath $Path).Length -gt $maxPacked) { throw '压缩快照超过 100 MiB 限制。' }
}

function Get-SnapshotHash($Path, $Stage, $Scope) {
    $meta = Expand-Snapshot $Path $Stage
    $lines = [Collections.Generic.List[string]]::new()
    if ($Scope -eq 'settings') {
        $config = Get-PortableConfig $meta.settings
        foreach ($p in $config.PSObject.Properties) {
            if ($p.Value -is [pscustomobject]) {
                foreach ($v in $p.Value.PSObject.Properties) { $lines.Add((ConvertTo-Json -InputObject @($p.Name, $v.Name, $v.Value) -Compress)) }
            } else { $lines.Add((ConvertTo-Json -InputObject @($p.Name, $p.Value) -Compress)) }
        }
    } else {
        $plugins = Join-Path $Stage 'plugins'
        foreach ($f in Get-PluginFiles $plugins 'plugins') { $lines.Add((ConvertTo-Json -InputObject @($f.Name, (Get-FileHash -LiteralPath $f.Item.FullName).Hash) -Compress)) }
        foreach ($d in Get-ChildItem -LiteralPath $plugins -Directory) { $lines.Add((ConvertTo-Json -InputObject @($d.Name, $meta.active.PSObject.Properties[$d.Name].Value) -Compress)) }
    }
    $lines.Sort([StringComparer]::Ordinal)
    return Get-TextHash ($lines -join "`n")
}

function Save-Baseline($Path, $Local, $Remote) {
    $temp = "$Path.new"
    Write-Object @{local = $Local; remote = $Remote} $temp
    Move-Item -LiteralPath $temp -Destination $Path -Force
}

function Restore-Snapshot($Path, $Stage, $Scope) {
    $metadata = Expand-Snapshot $Path $Stage
    $null = Assert-Plain $root
    $configPath = Join-Path $root 'config.json'
    $config = Read-Object (Assert-Plain $configPath).FullName
    $downloaded = if ($Scope -eq 'settings') { Get-PortableConfig $metadata.settings } else { [pscustomobject]@{} }
    foreach ($p in $downloaded.PSObject.Properties) {
        $old = Get-Property $config $p.Name
        if ($old -and $old.Value -is [pscustomobject]) {
            foreach ($field in $p.Value.PSObject.Properties) { Set-Property $old.Value $field.Name $field.Value }
        } else { Set-Property $config $p.Name $p.Value }
    }
    $incoming = @()
    if ($Scope -eq 'plugins') {
        $options = Get-Property $config 'plugins'
        if (-not $options -or $options.Value -isnot [pscustomobject]) { Set-Property $config 'plugins' ([pscustomobject]@{}) }
        $options = $config.plugins
        $active = Get-Property $options 'active'
        if (-not $active -or $active.Value -isnot [pscustomobject]) { Set-Property $options 'active' ([pscustomobject]@{}) }
        $incoming = @(Get-ChildItem -LiteralPath (Join-Path $Stage 'plugins') -Directory)
        foreach ($dir in $incoming) { Set-Property $options.active $dir.Name $metadata.active.PSObject.Properties[$dir.Name].Value }
    }
    $nextConfig = Join-Path $Stage 'config.next.json'
    Write-Object $config $nextConfig
    $plugins = Join-Path $root 'plugins'
    if ($incoming.Count) {
        $null = [IO.Directory]::CreateDirectory($plugins)
        $null = Assert-Plain $plugins
    }
    foreach ($dir in $incoming) {
        $destination = Join-Path $plugins $dir.Name
        if ((Test-Path -LiteralPath $destination) -and -not (Assert-Plain $destination).PSIsContainer) { throw '目标插件路径不是文件夹。' }
    }
    $backup = Join-Path $root ('webdav-backup-' + [DateTime]::Now.ToString('yyyyMMdd-HHmmss') + '-' + [Guid]::NewGuid().ToString('N').Substring(0,8))
    $oldPlugins = Join-Path $backup 'plugins'
    $null = [IO.Directory]::CreateDirectory($oldPlugins)
    $added = [Collections.Generic.List[string]]::new()
    try {
        foreach ($dir in $incoming) {
            $destination = Join-Path $plugins $dir.Name
            if (Test-Path -LiteralPath $destination) { [IO.Directory]::Move($destination, (Join-Path $oldPlugins $dir.Name)) }
            [IO.Directory]::Move($dir.FullName, $destination)
            $added.Add($dir.Name)
        }
        [IO.File]::Replace($nextConfig, $configPath, (Join-Path $backup 'config.json'))
    } catch {
        try {
            foreach ($id in $added) { [IO.Directory]::Move((Join-Path $plugins $id), (Join-Path (Join-Path $Stage 'plugins') $id)) }
            foreach ($dir in Get-ChildItem -LiteralPath $oldPlugins -Directory) { [IO.Directory]::Move($dir.FullName, (Join-Path $plugins $dir.Name)) }
        } catch { throw "Restore and rollback did not finish. Recover the replaced files from: $backup" }
        throw
    }
    return $backup
}

function Get-PendingPath($Scope) { return Join-Path $state "pending-$Scope.json" }

function Clear-Pending($Scope, $Pending) {
    foreach ($key in 'remoteZip', 'localZip') {
        $p = Get-Property $Pending $key
        if ($p -and $p.Value -and (Test-Path -LiteralPath $p.Value)) { Remove-Item -LiteralPath $p.Value -Force -ErrorAction SilentlyContinue }
    }
    $pendingPath = Get-PendingPath $Scope
    if (Test-Path -LiteralPath $pendingPath) { Remove-Item -LiteralPath $pendingPath -Force -ErrorAction SilentlyContinue }
}

function Save-Pending($Scope, $LocalHash, $RemoteHash, $BaselinePath, $RemoteZip, $LocalZip, $Conflict) {
    $pending = @{
        scope = $Scope; expected = $LocalHash; remote = $RemoteHash
        baseline = $BaselinePath; remoteZip = $RemoteZip; localZip = $LocalZip
        conflict = [bool]$Conflict; at = [DateTime]::UtcNow.ToString('o')
    }
    Write-Object $pending (Get-PendingPath $Scope)
}

function Get-Label($Scope) { if ($Scope -eq 'settings') { return '设置' } else { return '插件' } }

$work = $null
$lock = $null
try {
    $null = [IO.Directory]::CreateDirectory($state)
    $null = Assert-Plain $state
    $lock = [IO.File]::Open((Join-Path $state 'sync.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
    $parent = if ($Action -eq 'Restore') { (Assert-Plain $root).FullName } else { $state }
    $work = Join-Path $parent ([Guid]::NewGuid().ToString('N'))
    $null = [IO.Directory]::CreateDirectory($work)

    if ($Action -in 'Restore', 'KeepLocal') {
        $pendingPath = Get-PendingPath $Scope
        if (-not (Test-Path -LiteralPath $pendingPath)) {
            Write-Output "$(Get-Label $Scope)：当前没有待处理的冲突，可直接点击「立即同步」。"
            exit 0
        }
        $pending = Read-Object (Assert-Plain $pendingPath).FullName
        $localZip = Join-Path $work 'local.zip'
        New-Snapshot $localZip $Scope
        $local = Get-SnapshotHash $localZip (Join-Path $work 'local') $Scope
        if ($local -cne $pending.expected) {
            Write-Output "$(Get-Label $Scope)：本地数据已再次变化，请重新点击「立即同步」后再处理冲突。"
            exit 0
        }
        $remote = [string]$pending.remote
        if ($Action -eq 'Restore') {
            $backup = Restore-Snapshot $pending.remoteZip (Join-Path $work 'restore') $Scope
            $applied = Join-Path $work 'applied.zip'
            New-Snapshot $applied $Scope
            $local = Get-SnapshotHash $applied (Join-Path $work 'applied') $Scope
            Save-Baseline $pending.baseline $local $remote
            Clear-Pending $Scope $pending
            Write-Output "$(Get-Label $Scope)：已采用远端版本，请重启 Winc 生效。备份：$backup"
        } else {
            # 让下次同步识别为「本地已改、远端未变」，从而上传本地版本
            Save-Baseline $pending.baseline $remote $remote
            Clear-Pending $Scope $pending
            Write-Output "$(Get-Label $Scope)：已保留本地版本，请点击「立即同步」上传。"
        }
        exit 0
    }

    $scopes = @(
        if ($env:DAV_SYNC_SETTINGS -eq 'true') { 'settings' }
        if ($env:DAV_SYNC_PLUGINS -eq 'true') { 'plugins' }
    )
    if (-not $scopes.Count) { throw '请先在插件设置中开启「同步设置」或「同步插件」。' }
    $folder = Get-DavFolder
    $target = Join-Path $state (Get-TextHash ($folder.AbsoluteUri + "`n" + [string]$env:DAV_SYNC_USER))
    $null = [IO.Directory]::CreateDirectory($target)
    $null = Assert-Plain $target
    $lines = [Collections.Generic.List[string]]::new()
    $needsResolve = $false
    foreach ($scope in $scopes) {
        $label = Get-Label $scope
        try {
            $baselinePath = Join-Path $target "$scope.json"
            $previous = if (Test-Path -LiteralPath $baselinePath) { Read-Object (Assert-Plain $baselinePath).FullName } else { $null }
            $localZip = Join-Path $work "$scope-local.zip"
            $remoteZip = Join-Path $work "$scope-remote.zip"
            New-Snapshot $localZip $scope
            $local = Get-SnapshotHash $localZip (Join-Path $work "$scope-local") $scope
            $get = Invoke-WebDav 'GET' $remoteZip $scope '' (Join-Path $work "$scope-get")
            if ($get.Status -eq 404) {
                $null = Invoke-WebDav 'MKCOL' '' $scope '' (Join-Path $work "$scope-mkcol")
                $null = Invoke-WebDav 'PUT' $localZip $scope '*' (Join-Path $work "$scope-put")
                Save-Baseline $baselinePath $local $local
                $lines.Add("$label：已创建远端快照。")
                continue
            }
            $remote = Get-SnapshotHash $remoteZip (Join-Path $work "$scope-remote") $scope
            if ($local -ceq $remote -or ($previous -and $local -ceq $previous.local -and $remote -ceq $previous.remote)) {
                Save-Baseline $baselinePath $local $remote
                $lines.Add("$label：已同步。")
            } elseif ($previous -and $local -cne $previous.local -and $remote -ceq $previous.remote) {
                $etag = $get.ETag
                if (-not $etag) {
                    # 服务器未提供强 ETag：PUT 前重新读取远端并比对内容哈希，确认基线未变
                    $verifyZip = Join-Path $work "$scope-verify.zip"
                    $verifyGet = Invoke-WebDav 'GET' $verifyZip $scope '' (Join-Path $work "$scope-verify")
                    if ($verifyGet.Status -ne 200) { throw '远端快照已消失，请重试同步。' }
                    $verify = Get-SnapshotHash $verifyZip (Join-Path $work "$scope-verify-stage") $scope
                    if ($verify -cne $remote) { throw '远端在同步期间已变化，请重试同步。' }
                }
                $null = Invoke-WebDav 'PUT' $localZip $scope $etag (Join-Path $work "$scope-put")
                Save-Baseline $baselinePath $local $local
                $lines.Add("$label：已上传本地更改。")
            } else {
                $conflict = (-not $previous) -or ($local -cne $previous.local)
                $remoteCopy = Join-Path $target "$scope-conflict-remote.zip"
                $localCopy = Join-Path $target "$scope-conflict-local.zip"
                Move-Item -LiteralPath $remoteZip -Destination $remoteCopy -Force
                if ($conflict) { Move-Item -LiteralPath $localZip -Destination $localCopy -Force } else { $localCopy = '' }
                Save-Pending $scope $local $remote $baselinePath $remoteCopy $localCopy $conflict
                $needsResolve = $true
                if ($conflict) { $lines.Add("$label：冲突（本地与远端均有修改），未覆盖。") }
                else { $lines.Add("$label：远端有更新，未覆盖本地。") }
            }
        } catch {
            $lines.Add("$label：同步失败——$($_.Exception.Message)")
        }
    }
    if ($needsResolve) { $lines.Add('请运行「处理同步冲突」选择保留本地或采用远端。') }
    Write-Output ($lines -join "`n")
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
} finally {
    if ($work -and (Test-Path -LiteralPath $work)) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
    if ($lock) { $lock.Dispose() }
}
