[CmdletBinding()]
param([switch]$Check, [string]$InterfaceAlias)

$ErrorActionPreference = 'Stop'
$portalName = 'net.zju.edu.cn'
$portalFallback = '10.50.254.11'

function Get-CampusConnection {
    param([string]$Alias)

    $profile = Get-NetConnectionProfile -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^ZJUWLAN(?: \d+)?$' -and
            (-not $Alias -or $_.InterfaceAlias -eq $Alias) } |
        Select-Object -First 1
    if (-not $profile) { return }
    $Alias = $profile.InterfaceAlias
    $adapter = Get-NetAdapter -Name $Alias -ErrorAction SilentlyContinue
    if ($adapter.Status -ne 'Up') { return }

    $address = Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.AddressState -eq 'Preferred' -and $_.IPAddress -notlike '169.254.*' } |
        Select-Object -First 1 -ExpandProperty IPAddress
    if (-not $address) { return }
    $guid = ([guid]$adapter.InterfaceGuid).ToString('B')
    $logName = 'Microsoft-Windows-WLAN-AutoConfig/Operational'
    $connected = Get-WinEvent -LogName $logName -MaxEvents 1 -ErrorAction SilentlyContinue -FilterXPath (
        "*[System[EventID=8001] and EventData[Data[@Name='InterfaceGuid']='$guid' and Data[@Name='SSID']='ZJUWLAN']]"
    )
    [pscustomobject]@{ Address = $address; Index = $adapter.ifIndex; ConnectionId = [string]$connected.RecordId }
}

function Get-PortalAddresses {
    param($Connection)

    # Query the DNS servers assigned to Wi-Fi through the same Wi-Fi interface.
    $servers = (Get-DnsClientServerAddress -InterfaceIndex $Connection.Index -AddressFamily IPv4).ServerAddresses
    $query = [byte[]](0,0,1,0,0,1,0,0,0,0,0,0,3,110,101,116,3,122,106,117,3,101,100,117,2,99,110,0,0,1,0,1)
    $id = Get-Random -Maximum 65536
    $query[0] = $id -shr 8
    $query[1] = $id -band 255
    foreach ($server in $servers) {
        $socket = [Net.Sockets.Socket]::new('InterNetwork', 'Dgram', 'Udp')
        try {
            # IP_UNICAST_IF is 31 and expects an interface index in network order.
            $socket.SetSocketOption([Net.Sockets.SocketOptionLevel]::IP, [Net.Sockets.SocketOptionName]31,
                [Net.IPAddress]::HostToNetworkOrder([int]$Connection.Index))
            $socket.Bind([Net.IPEndPoint]::new([Net.IPAddress]::Parse($Connection.Address), 0))
            $socket.ReceiveTimeout = 1200
            $socket.Connect([Net.IPEndPoint]::new([Net.IPAddress]::Parse($server), 53))
            $null = $socket.Send($query)
            $buffer = [byte[]]::new(4096)
            $length = $socket.Receive($buffer)
            if ($length -lt $query.Length -or $buffer[0] -ne $query[0] -or
                $buffer[1] -ne $query[1] -or ($buffer[2] -band 130) -ne 128 -or
                ($buffer[3] -band 15) -ne 0) { continue }
            $offset = $query.Length
            $count = 256 * $buffer[6] + $buffer[7]
            for ($i = 0; $i -lt $count -and $offset -lt $length; $i++) {
                while ($offset -lt $length -and $buffer[$offset] -gt 0 -and $buffer[$offset] -lt 64) {
                    $offset += 1 + $buffer[$offset]
                }
                if ($offset -ge $length) { break }
                if ($buffer[$offset] -ge 192) { $offset += 2 } else { $offset++ }
                if ($offset + 10 -gt $length) { break }
                $size = 256 * $buffer[$offset + 8] + $buffer[$offset + 9]
                $isA = $buffer[$offset] -eq 0 -and $buffer[$offset + 1] -eq 1 -and
                    $buffer[$offset + 2] -eq 0 -and $buffer[$offset + 3] -eq 1
                $offset += 10
                if ($offset + $size -gt $length) { break }
                if ($isA -and $size -eq 4 -and $buffer[$offset] -eq 10) {
                    ($buffer[$offset..($offset + 3)] -join '.')
                    return
                }
                $offset += $size
            }
        } catch {
            # Leave the next DHCP resolver or the verified campus IP available.
        } finally {
            $socket.Dispose()
        }
    }
}

function Invoke-Portal {
    param([string]$Source, [string]$Node, [string]$Path, [System.Collections.IDictionary]$Query)

    $url = "https://$portalName/$Path"
    if ($Query) {
        $parts = foreach ($key in $Query.Keys) {
            [uri]::EscapeDataString([string]$key) + '=' + [uri]::EscapeDataString([string]$Query[$key])
        }
        $url += '?' + ($parts -join '&')
    }
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = Join-Path $env:SystemRoot 'System32\curl.exe'
    $start.Arguments = '-q -4fsS --noproxy "*" --connect-timeout 3 --max-time 7 --max-filesize 65536' +
        " --proto =https --interface $Source --resolve ${portalName}:443:$Node --config -"
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = [Text.Encoding]::UTF8
    $proc = [Diagnostics.Process]::Start($start)
    try {
        $output = $proc.StandardOutput.ReadToEndAsync()
        $errorText = $proc.StandardError.ReadToEndAsync()
        # The request URL can carry authentication parameters. Keep it off process arguments and logs.
        $proc.StandardInput.WriteLine('url = "' + $url + '"')
        $proc.StandardInput.Close()
        if (-not $proc.WaitForExit(10000)) {
            $proc.Kill()
            throw 'PortalTimeout'
        }
        if ($proc.ExitCode -ne 0) { throw 'PortalTransport' }
        $output.GetAwaiter().GetResult()
    } finally {
        $proc.Dispose()
    }
}

function Read-PortalJson {
    param([string]$Result)

    $value = $Result.Trim()
    if ($value -match '(?s)^zjuAuth\((.*)\);?$') { $value = $Matches[1] }
    if ($value -notmatch '^\{') { throw 'PortalResponse' }
    $value | ConvertFrom-Json
}

function Get-PortalStatus {
    param($Connection)

    $nodes = @(Get-PortalAddresses $Connection) + @($portalFallback)
    foreach ($node in ($nodes | Select-Object -Unique)) {
        try {
            $status = (Invoke-Portal $Connection.Address $node 'cgi-bin/rad_user_info').Trim()
            if ($status -eq 'not_online' -or $status -eq 'not_online_error') {
                return [pscustomobject]@{ State = 'Offline'; Node = $node }
            }
            $fields = $status.Split(',')
            if ($fields.Length -ge 10 -and $fields[1] -match '^\d+$' -and $fields[8] -eq $Connection.Address) {
                return [pscustomobject]@{ State = 'Online'; Node = $node }
            }
        } catch { }
    }
    [pscustomobject]@{ State = 'Unavailable'; Node = $null }
}

function Invoke-CampusLogin {
    param($Connection, [string]$Node, [PSCredential]$Credential)

    $landing = Invoke-Portal $Connection.Address $Node 'index_1.html'
    $ac = '81'
    if ($landing -match '(?i)\bsrun_portal_pc\?ac_id=(\d{1,5})\b') { $ac = $Matches[1] }
    $page = Invoke-Portal $Connection.Address $Node 'srun_portal_pc' ([ordered]@{ ac_id = $ac; theme = 'zju' })
    if ($page -notmatch '\bip\s*:\s*"([\d.]+)"' -or $Matches[1] -ne $Connection.Address) {
        return 'PortalIpMismatch'
    }

    $challenge = Read-PortalJson (Invoke-Portal $Connection.Address $Node 'cgi-bin/get_challenge' ([ordered]@{
        callback = 'zjuAuth'; username = $Credential.UserName; ip = $Connection.Address
        _ = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    }))
    if ($challenge.challenge -notmatch '^[a-fA-F0-9]{32,128}$' -or
        ($challenge.client_ip -and $challenge.client_ip -ne $Connection.Address)) { return 'InvalidChallenge' }
    $secret = $Credential.GetNetworkCredential().Password
    $token = $challenge.challenge
    $json = [ordered]@{
        username = $Credential.UserName; password = $secret; ip = $Connection.Address
        acid = $ac; enc_ver = 'srun_bx1'
    } | ConvertTo-Json -Compress
    $info = [Srun]::Encode($json, $token)
    $digest = [Srun]::PasswordDigest($secret, $token)
    $checksum = [Srun]::Checksum($token + $Credential.UserName + $token + $digest + $token +
        $ac + $token + $Connection.Address + $token + '200' + $token + '1' + $token + $info)
    $result = Read-PortalJson (Invoke-Portal $Connection.Address $Node 'cgi-bin/srun_portal' ([ordered]@{
        callback = 'zjuAuth'; action = 'login'; username = $Credential.UserName; password = '{MD5}' + $digest
        os = 'Windows NT'; name = 'Windows'; double_stack = '0'; chksum = $checksum
        info = $info; ac_id = $ac; ip = $Connection.Address; n = '200'; type = '1'
        _ = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    }))
    if ($result.error -eq 'ok' -or $result.ecode -eq 'E0000' -or
        $result.suc_msg -eq 'ip_already_online_error' -or $result.error_msg -eq 'ip_already_online_error') {
        return 'Accepted'
    }
    'Rejected'
}

function Get-NextState {
    param($Previous, [string]$Status, [string]$Address, [string]$Boot, [string]$ConnectionId)

    $sameConnection = $Previous.Address -eq $Address -and $Previous.Boot -eq $Boot -and
        [string]$Previous.ConnectionId -eq $ConnectionId
    switch ($Status) {
        'Away' { return 'Away' }
        'Unavailable' {
            if ($sameConnection -and $Previous.Status -eq 'Tried') { return 'Tried' }
            return 'Unavailable'
        }
        'Online' { return 'Online' }
        'Offline' {
            if ($sameConnection -and $Previous.Status -eq 'Tried') { return 'Tried' }
            return 'Attempt'
        }
        default { throw 'InvalidStatus' }
    }
}

function Save-RunState {
    param($State, [string]$Path)

    $tempPath = "$Path.tmp"
    [IO.File]::WriteAllText($tempPath, ($State | ConvertTo-Json -Compress))
    if ([IO.File]::Exists($Path)) { [IO.File]::Replace($tempPath, $Path, [NullString]::Value) }
    else { [IO.File]::Move($tempPath, $Path) }
}

function Write-RunLog {
    param([string]$Event)

    $path = Join-Path $PSScriptRoot 'activity.log'
    if ([IO.File]::Exists($path) -and (Get-Item -LiteralPath $path).Length -ge 128KB) {
        Move-Item -LiteralPath $path -Destination "$path.old" -Force
    }
    $localTime = [DateTimeOffset]::UtcNow.ToOffset([TimeSpan]::FromHours(8)).ToString('yyyy-MM-dd HH:mm:ss zzz')
    [IO.File]::AppendAllText($path, "$localTime $Event`r`n")
}

function Invoke-CampusRun {
    if ($Check) {
        $connection = Get-CampusConnection $InterfaceAlias
        if (-not $connection) { 'Away'; return }
        (Get-PortalStatus $connection).State
        return
    }

    $config = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'settings.json') | ConvertFrom-Json
    $connection = Get-CampusConnection $config.InterfaceAlias
    $observed = if ($connection) { Get-PortalStatus $connection } else { @{ State = 'Away' } }
    $boot = (Get-CimInstance -ClassName Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().ToString('o')
    $path = Join-Path $PSScriptRoot 'state.json'
    $previous = if (Test-Path -LiteralPath $path) { Get-Content -Raw -LiteralPath $path | ConvertFrom-Json }
    $next = Get-NextState $previous $observed.State $connection.Address $boot $connection.ConnectionId
    $state = [ordered]@{
        Status = $next; Address = [string]$connection.Address; Boot = $boot
        ConnectionId = [string]$connection.ConnectionId
    }

    if ($next -eq 'Attempt') {
        Add-Type -Path (Join-Path $PSScriptRoot 'Srun.cs')
        Add-Type -AssemblyName System.Security
        $bytes = [Security.Cryptography.ProtectedData]::Unprotect(
            [Convert]::FromBase64String($config.Secret), $null, [Security.Cryptography.DataProtectionScope]::LocalMachine)
        try { $secret = ConvertTo-SecureString ([Text.Encoding]::UTF8.GetString($bytes)) -AsPlainText -Force }
        finally { [array]::Clear($bytes, 0, $bytes.Length) }
        $credential = [PSCredential]::new($config.UserName, $secret)
        # Commit the attempt before sending authentication, including when the server reply is lost.
        $state.Status = 'Tried'
        Save-RunState $state $path
        Write-RunLog 'LoginAttempt'
        try { $result = Invoke-CampusLogin $connection $observed.Node $credential }
        catch { $result = 'PortalError' }
        Write-RunLog "LoginResult $result"
        # Leave the attempt recorded until a later read-only check confirms Online.
        return
    }
    if ($previous.Status -ne $state.Status -or $previous.Address -ne $state.Address -or
        $previous.Boot -ne $state.Boot -or
        [string]$previous.ConnectionId -ne $state.ConnectionId) {
        Save-RunState $state $path
        Write-RunLog "$next ($($observed.State))"
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    try { Invoke-CampusRun }
    catch {
        if ($Check) { throw }
        Write-RunLog 'RuntimeError'
        exit 1
    }
}
