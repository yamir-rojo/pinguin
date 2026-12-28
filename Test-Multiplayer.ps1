#Requires -Version 7.2
[CmdletBinding()]
param(
    [ValidateRange(1, 65535)]
    [int]$Port,
    [string]$ServerPath = (Join-Path $PSScriptRoot 'Pinguin.exe')
)

$ErrorActionPreference = 'Stop'
$exe = (Resolve-Path -LiteralPath $ServerPath).Path
if (!('PinguinTests.WireClient' -as [type])) {
    Add-Type -Path (Join-Path $PSScriptRoot 'tests/WireClient.cs')
}
if (!$PSBoundParameters.ContainsKey('Port')) {
    $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    try {
        $probe.Start()
        $Port = $probe.LocalEndpoint.Port
    } finally { $probe.Stop() }
}

$endpoint = '127.0.0.1'
$work = [IO.Directory]::CreateTempSubdirectory('pinguin-multi-')
$world = Join-Path $work.FullName "pinguin-$Port.world"
$server = $null
$first = $null
$second = $null
$incomplete = $null
$faulty = $null

function Start-TestServer {
    $info = [Diagnostics.ProcessStartInfo]::new($exe)
    $info.WorkingDirectory = $work.FullName
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = [Text.Encoding]::UTF8
    $info.ArgumentList.Add([string]$Port)
    $process = [Diagnostics.Process]::Start($info)
    $logs = $process.StandardOutput.ReadToEndAsync()
    $errors = $process.StandardError.ReadToEndAsync()
    return [pscustomobject]@{ Process = $process; Logs = $logs; Errors = $errors }
}

function Stop-TestServer($Instance) {
    if (!$Instance.Process.HasExited) {
        $Instance.Process.StandardInput.WriteLine('stop')
        if (!$Instance.Process.WaitForExit(5000)) {
            $Instance.Process.Kill()
            $Instance.Process.WaitForExit()
            $tail = ($Instance.Logs.GetAwaiter().GetResult() -split '\r?\n' | Select-Object -Last 8) -join "`n"
            throw "Server failed to stop via its console. Last log lines:`n$tail"
        }
    }
    if ($Instance.Process.ExitCode -ne 0) {
        throw "Test server exited $($Instance.Process.ExitCode): $($Instance.Errors.GetAwaiter().GetResult())"
    }
}

function Assert-Online([int]$Players) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    do {
        if ($server.Process.HasExited) {
            throw "Server exited while querying status: $($server.Errors.GetAwaiter().GetResult())"
        }
        try {
            $json = [PinguinTests.WireClient]::QueryStatusAsync($endpoint, $Port).GetAwaiter().GetResult()
            $status = ConvertFrom-Json -InputObject $json
        } catch [Net.Sockets.SocketException] {
            Start-Sleep -Milliseconds 25
            continue
        }
        if ($status.version.protocol -ne 779 -or $status.players.max -ne 128) {
            throw "Unexpected protocol or player capacity: $json"
        }
        if ($status.players.online -eq $Players) { return }
        Start-Sleep -Milliseconds 25
    } while ($timer.ElapsedMilliseconds -lt 5000)
    throw "Expected $Players online, received $($status.players.online)"
}

function Open-Player([string]$Name, [Guid]$Identity, [int]$Protocol = 779) {
    $client = [PinguinTests.WireClient]::OpenAsync($endpoint, $Port, $Protocol).GetAwaiter().GetResult()
    try {
        [void]$client.LoginAsync($Name, $Identity).GetAwaiter().GetResult()
        return $client
    } catch {
        $client.Dispose()
        throw "Login failed for $Name using protocol ${Protocol}: $($_.Exception.Message)"
    }
}

function Read-Wire($Client) { $Client.ReadAsync().GetAwaiter().GetResult() }

function Write-Wire($Client, [int]$Id, [byte[]]$Payload) {
    [void]$Client.SendAsync($Id, $Payload).GetAwaiter().GetResult()
}

function Get-Hex([byte[]]$Bytes) { [Convert]::ToHexString($Bytes) }

function Assert-Movement($Client, [int]$Id, [int]$ExpectedEntity, [string]$Position) {
    for ($i = 0; $i -lt 256; $i++) {
        $packet = Read-Wire $Client
        if ($packet.Id -ne $Id) { continue }
        [int]$offset = 0
        $entity = [PinguinTests.WireClient]::ReadVarInt($packet.Payload, [ref]$offset)
        if ($entity -ne $ExpectedEntity) { continue }
        if ($Position) {
            if ($Id -eq 36) {
                $path = [PinguinTests.WireClient]::ReadVarInt($packet.Payload, [ref]$offset)
                if ($path -ne 0 -or $packet.Payload.Length -lt ($offset + 24) -or
                    (Get-Hex $packet.Payload[$offset..($offset + 23)]) -ne $Position) {
                    throw "Entity $entity received an unexpected absolute position"
                }
            } elseif ((Get-Hex $packet.Payload[$offset..($packet.Payload.Length - 1)]) -ne $Position) {
                throw "Entity $entity received an unexpected relative position"
            }
        }
        return
    }
    throw "Expected packet $Id for entity $ExpectedEntity"
}

function Assert-Peer($Observer, $Peer, [Guid]$Identity) {
    $uuid = Get-Hex ([PinguinTests.WireClient]::UuidBytes($Identity))
    $sawInfo = $false
    for ($i = 0; $i -lt 256; $i++) {
        $packet = Read-Wire $Observer
        if ($packet.Id -eq 72 -and $packet.Payload.Length -ge 18 -and
            ($packet.Payload[0] -band 1) -and (Get-Hex $packet.Payload).Contains($uuid)) {
            $sawInfo = $true
        }
        if ($packet.Id -ne 1) { continue }
        [int]$offset = 0
        $entity = [PinguinTests.WireClient]::ReadVarInt($packet.Payload, [ref]$offset)
        if ($entity -ne $Peer.EntityId) { continue }
        if (!$sawInfo -or $packet.Payload.Length -lt ($offset + 16) -or
            (Get-Hex $packet.Payload[$offset..($offset + 15)]) -ne $uuid) {
            throw "Entity $entity appeared without its matching player profile"
        }
        return
    }
    throw "Peer entity $($Peer.EntityId) did not appear"
}

function Assert-Removed($Observer, [int]$EntityId, [Guid]$Identity) {
    $uuid = Get-Hex ([PinguinTests.WireClient]::UuidBytes($Identity))
    $removedEntity = $false
    $removedProfile = $false
    for ($i = 0; $i -lt 256; $i++) {
        $packet = Read-Wire $Observer
        if ($packet.Id -eq 71 -and (Get-Hex $packet.Payload) -eq "01$uuid") { $removedProfile = $true }
        if ($packet.Id -eq 79) {
            [int]$offset = 0
            $count = [PinguinTests.WireClient]::ReadVarInt($packet.Payload, [ref]$offset)
            for ($j = 0; $j -lt $count; $j++) {
                if ([PinguinTests.WireClient]::ReadVarInt($packet.Payload, [ref]$offset) -eq $EntityId) {
                    $removedEntity = $true
                }
            }
        }
        if ($removedEntity -and $removedProfile) { return }
    }
    throw "Entity $EntityId or its profile remained after disconnect"
}

function Move-Player($Client, [string]$Position) {
    Write-Wire $Client 30 ([byte[]]([Convert]::FromHexString($Position) + @(1)))
}

function Assert-BlockUpdate($Client, [string]$Expected) {
    for ($i = 0; $i -lt 256; $i++) {
        $packet = Read-Wire $Client
        if ($packet.Id -eq 9 -and (Get-Hex $packet.Payload) -eq $Expected) { return }
    }
    throw "Expected block update $Expected"
}

function Assert-BlockAck($Client, [byte]$Sequence) {
    for ($i = 0; $i -lt 256; $i++) {
        $packet = Read-Wire $Client
        if ($packet.Id -eq 5 -and $packet.Payload.Length -eq 1 -and $packet.Payload[0] -eq $Sequence) { return }
    }
    throw "Expected block acknowledgement $Sequence"
}

function Assert-WireClosed($Stream) {
    $Stream.ReadTimeout = 3000
    try {
        if ($Stream.ReadByte() -ne -1) { throw 'Malformed login received a response' }
    } catch [IO.IOException] {
        $reason = $_.Exception.InnerException
        if ($reason -isnot [Net.Sockets.SocketException] -or
            $reason.SocketErrorCode -notin @('ConnectionAborted', 'ConnectionReset')) { throw }
    }
}

try {
    $server = Start-TestServer
    Assert-Online 0
    $server.Process.Refresh()
    $baselineHandles = $server.Process.HandleCount

    $incomplete = [Net.Sockets.TcpClient]::new($endpoint, $Port)
    $stream = $incomplete.GetStream()
    $hostBytes = [Text.Encoding]::UTF8.GetBytes($endpoint)
    $handshake = [byte[]](@(0,139,6,$hostBytes.Length) + $hostBytes + @(($Port -shr 8),($Port -band 255),2))
    # Leave the declared login packet incomplete while the good players connect.
    $stream.Write([byte[]](@($handshake.Length) + $handshake + @(26,0,8,88)))
    $firstId = [Guid]::NewGuid()
    $secondId = [Guid]::NewGuid()
    $first = Open-Player 'PingTestA' $firstId
    $second = Open-Player 'PingTestB' $secondId 778
    if ($first.EntityId -eq $second.EntityId -or $first.SpawnPosition.Length -ne 24 -or $second.SpawnPosition.Length -ne 24) {
        throw 'The two clients did not get independent play sessions'
    }
    'PASS TEST-01: independent 26.4.1 and 26.4 play sessions'

    Assert-Peer $first $second $secondId
    Assert-Peer $second $first $firstId
    'PASS TEST-02: both clients see the other profile and player entity'

    # (1.5,64,0.5) then (8.5,64,1.5), inside the shared spawn column.
    $firstPosition = '3FF800000000000040500000000000003FE0000000000000'
    $secondPosition = '402100000000000040500000000000003FF8000000000000'
    $fragment = [byte[]](@(26,30) + [Convert]::FromHexString($firstPosition) + @(1))
    [void]$first.SendRawAsync($fragment[0..6]).GetAwaiter().GetResult()
    Move-Player $second $secondPosition
    Assert-Movement $first 36 $second.EntityId $secondPosition
    [void]$first.SendRawAsync($fragment[7..($fragment.Length - 1)]).GetAwaiter().GetResult()
    Assert-Movement $second 55 $first.EntityId '01100000000000'
    Write-Wire $first 32 ([Convert]::FromHexString('42B40000C234000001'))
    Assert-Movement $second 58 $first.EntityId '0140E0'
    Write-Wire $second 31 ([Convert]::FromHexString('401E00000000000040500000000000003FF8000000000000C2B400004234000001'))
    Assert-Movement $first 56 $second.EntityId '01F00000000000C020'
    Assert-Movement $first 86 $second.EntityId 'C0'
    Move-Player $second '404040000000000040500000000000003FE0000000000000'
    Assert-Removed $first $second.EntityId $secondId
    Assert-Removed $second $first.EntityId $firstId
    Move-Player $second '3FE000000000000040500000000000003FE0000000000000'
    Assert-Peer $first $second $secondId
    Assert-Peer $second $first $firstId
    'PASS: head angle and visibility restored after leaving and returning'
    'PASS TEST-03: relative and absolute movement and angles propagate while play input is fragmented'

    # Complete the stalled login with an invalid username byte.
    $badName = [byte[]]::new(23)
    $badName[0] = 255
    $stream.Write($badName)
    Assert-WireClosed $stream
    $incomplete.Dispose()
    $incomplete = $null

    $faulty = Open-Player 'PingFaulty' ([Guid]::NewGuid())
    Assert-Online 3
    Write-Wire $faulty 30 ([byte[]]::new(0))
    Assert-Online 2
    $faulty.Dispose()
    $faulty = $null
    'PASS: incomplete and malformed login and play traffic isolated from valid sessions'

    $target = '000000800000003F'
    $clicked = '000000800000003E'
    $dig = [byte[]](@(0) + [Convert]::FromHexString($target) + @(1,42))
    $place = [byte[]](@(0) + [Convert]::FromHexString($clicked) + @(1) +
        [Convert]::FromHexString('3F0000003F8000003F000000') + @(0,0,43))
    Write-Wire $first 41 $dig
    Assert-BlockUpdate $first ($target + '00')
    Assert-BlockUpdate $second ($target + '00')
    Assert-BlockAck $first 42
    Write-Wire $second 66 $place
    Assert-BlockUpdate $second ($target + '01')
    Assert-BlockUpdate $first ($target + '01')
    Assert-BlockAck $second 43
    # Same edit from both sessions must produce just one persisted deviation.
    Write-Wire $first 41 $dig
    Write-Wire $second 41 $dig
    Assert-BlockAck $first 42
    Assert-BlockAck $second 42
    if ((Get-Hex ([IO.File]::ReadAllBytes($world))) -ne ($target + '00')) { throw 'Concurrent edit diverged' }
    Write-Wire $second 66 $place
    Assert-BlockUpdate $first ($target + '01')
    Assert-BlockAck $second 43
    'PASS TEST-04: break and placement propagate across clients'

    Assert-Online 2
    'PASS TEST-07: status responds during play and reports two players'

    $departedEntity = $second.EntityId
    $second.Dispose()
    $second = $null
    Assert-Removed $first $departedEntity $secondId
    Assert-Online 1
    Write-Wire $first 41 $dig
    Assert-BlockUpdate $first ($target + '00')
    Assert-BlockAck $first 42
    'PASS TEST-05: disconnect removes the departing peer and the remaining client can edit'

    $second = Open-Player 'PingTestB' $secondId 778
    if ($second.EntityId -eq $first.EntityId) { throw 'Reconnect collided with active entity ID' }
    Assert-Peer $first $second $secondId
    Assert-Peer $second $first $firstId
    Assert-Online 2
    Move-Player $second $secondPosition
    $duplicate = $false
    $sawReconnectMovement = $false
    for ($i = 0; $i -lt 256; $i++) {
        $packet = Read-Wire $first
        if ($packet.Id -ne 1 -and $packet.Id -ne 36) { continue }
        [int]$offset = 0
        $entity = [PinguinTests.WireClient]::ReadVarInt($packet.Payload, [ref]$offset)
        if ($packet.Id -eq 1 -and $entity -eq $second.EntityId) { $duplicate = $true }
        if ($packet.Id -eq 36 -and $entity -eq $second.EntityId) {
            $sawReconnectMovement = $true
            break
        }
    }
    if ($duplicate -or !$sawReconnectMovement) { throw 'Reconnect duplicated the entity or did not resume movement' }
    'PASS TEST-06: reconnect restores one visible, moving peer'

    $second.Dispose()
    $second = $null
    $first.Dispose()
    $first = $null
    Stop-TestServer $server
    $server.Process.Dispose()
    $server = $null
    if (!(Test-Path -LiteralPath $world -PathType Leaf)) { throw 'No world data was saved' }
    $server = Start-TestServer
    Assert-Online 0
    $first = Open-Player 'PingTestA' $firstId
    Assert-BlockUpdate $first ($target + '00')
    'PASS TEST-08: the edited block is restored after a server restart'
    $first.Dispose()
    $first = $null
    Assert-Online 0

    for ($i = 0; $i -lt 20; $i++) {
        $first = Open-Player "PingCycle$i" ([Guid]::NewGuid())
        Assert-Online 1
        $first.Dispose()
        $first = $null
        Assert-Online 0
    }
    'PASS TEST-09: twenty sequential play connections and disconnects'

    $server.Process.Refresh()
    $afterHandles = $server.Process.HandleCount
    if ($afterHandles -gt ($baselineHandles + 4)) {
        throw "Server handle count grew from $baselineHandles to $afterHandles after clients disconnected"
    }
    $first = Open-Player 'PingReuseA' ([Guid]::NewGuid())
    $second = Open-Player 'PingReuseB' ([Guid]::NewGuid())
    Assert-Online 2
    "PASS TEST-11: two slots reusable after cycles; handles $baselineHandles before and $afterHandles after"

    # Keep the committed world open without FILE_SHARE_DELETE. Atomic replacement must fail.
    Assert-BlockUpdate $first ($target + '00')
    $locked = [IO.File]::Open($world, 'Open', 'Read', 'Read')
    try {
        Write-Wire $first 66 $place
        Assert-BlockUpdate $first ($target + '00')
        Assert-BlockAck $first 43
    } finally { $locked.Dispose() }
    if ((Get-Hex ([IO.File]::ReadAllBytes($world))) -ne ($target + '00')) { throw 'Locked world changed' }
    Write-Wire $first 66 $place
    Assert-BlockUpdate $first ($target + '01')
    Assert-BlockAck $first 43
    if ((Get-Item $world).Length -ne 0) { throw 'Save retry failed' }
    'PASS: failed atomic save preserves the last committed state and retry succeeds'
    Stop-TestServer $server
} catch {
    if ($server -and $server.Process.HasExited) {
        Write-Verbose $server.Logs.GetAwaiter().GetResult()
        Write-Warning $server.Errors.GetAwaiter().GetResult()
    }
    throw
} finally {
    if ($faulty) { $faulty.Dispose() }
    if ($incomplete) { $incomplete.Dispose() }
    if ($second) { $second.Dispose() }
    if ($first) { $first.Dispose() }
    if ($server) {
        if (!$server.Process.HasExited) { $server.Process.Kill(); $server.Process.WaitForExit() }
        $server.Process.Dispose()
    }
    if (Test-Path -LiteralPath $world -PathType Leaf) { Remove-Item -LiteralPath $world }
    $work.Delete()
}
