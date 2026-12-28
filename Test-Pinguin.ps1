param(
    [int]$Port = 25566,
    [string]$ServerPath = (Join-Path $PSScriptRoot 'Pinguin.exe')
)
$ErrorActionPreference = 'Stop'

function Read-VarInt($Stream) {
    $value = 0
    for ($shift = 0; $shift -lt 35; $shift += 7) {
        $byte = $Stream.ReadByte()
        if ($byte -lt 0) { throw 'Unexpected EOF' }
        $value = $value -bor (($byte -band 127) -shl $shift)
        if ($byte -lt 128) { return $value }
    }
    throw 'Invalid VarInt'
}

function Test-ChunkLighting([byte[]]$Frame) {
    $chunk = [IO.MemoryStream]::new($Frame)
    try {
        $chunk.Position = 9 # Packet ID and two 32-bit coordinates.
        if ((Read-VarInt $chunk) -ne 0) { throw 'Expected no flat-world heightmaps' }
        $sectionBytes = Read-VarInt $chunk
        if ($sectionBytes -lt 1 -or $sectionBytes -ge ($chunk.Length - $chunk.Position)) {
            throw 'Invalid flat-world section length'
        }
        $chunk.Position += $sectionBytes
        if ((Read-VarInt $chunk) -ne 0) { throw 'Expected no flat-world block entities' }

        # Sky, block, empty sky, and empty block masks are byte arrays in protocol 779.
        foreach ($expected in @('00FEFF03', '', 'FF01', 'FFFFFF03')) {
            $size = Read-VarInt $chunk
            if ($size -ne ($expected.Length / 2)) { throw 'Unexpected lighting mask length' }
            $mask = [byte[]]::new($size)
            $chunk.ReadExactly($mask)
            if ([Convert]::ToHexString($mask) -ne $expected) { throw 'Unexpected lighting mask bits' }
        }
        if ((Read-VarInt $chunk) -ne 17) { throw 'Expected seventeen sky light layers' }
        $layer = [byte[]]::new(2048)
        for ($i=0; $i -lt 17; $i++) {
            if ((Read-VarInt $chunk) -ne $layer.Length) { throw 'Unexpected sky light layer length' }
            $chunk.ReadExactly($layer)
        }
        if ((Read-VarInt $chunk) -ne 0 -or $chunk.Position -ne $chunk.Length) {
            throw 'Unexpected block light layers or trailing chunk bytes'
        }
    } finally { $chunk.Dispose() }
}

function Connect-TestServer([Diagnostics.Process]$Process) {
    for ($attempt = 0; $attempt -lt 40; $attempt++) {
        $connection = [Net.Sockets.TcpClient]::new()
        try {
            $connection.Connect('127.0.0.1', $Port)
            if ($Process.HasExited) { throw 'Pingüin exited during startup' }
            return $connection
        } catch {
            $connection.Dispose()
            if ($Process.HasExited) { throw 'Pingüin exited during startup' }
            Start-Sleep -Milliseconds 25
        }
    }
    throw 'Pingüin did not start'
}

$exe = (Resolve-Path -LiteralPath $ServerPath).Path
$work = [IO.Directory]::CreateTempSubdirectory('pinguin-test-')
$worldFile = Join-Path $work.FullName "pinguin-$Port.world"
$server = $null
try {
    $server = Start-Process -FilePath $exe -ArgumentList $Port -WorkingDirectory $work.FullName -WindowStyle Hidden -PassThru
    $client = Connect-TestServer $server
    try {
        $stream = $client.GetStream()
        $stream.ReadTimeout = 3000
        # A declared packet size of 4097 must be rejected before reading its body.
        $bad = [byte[]](129, 32)
        $stream.Write($bad)
        if ($stream.ReadByte() -ne -1) { throw 'Oversized packet accepted' }
    } finally { $client.Dispose() }

    foreach ($probe in @(767, -1)) {
        # Horizon opens login first and waits for a separate status response.
        $idleLogin = [Net.Sockets.TcpClient]::new('127.0.0.1', $Port)
        $client = [Net.Sockets.TcpClient]::new('127.0.0.1', $Port)
        try {
            $stream = $client.GetStream()
            $stream.ReadTimeout = 1500
            $protocol = if ($probe -eq -1) { [byte[]](255,255,255,255,15) } else { [byte[]](255,5) }
            $hostBytes = [Text.Encoding]::UTF8.GetBytes('localhost')
            $handshake = [byte[]](@(0) + $protocol + @($hostBytes.Length) + $hostBytes + @(($Port -shr 8), ($Port -band 255), 1))
            $request = [byte[]](@($handshake.Length) + $handshake + @(1,0))
            $stream.Write($request)
            $length = Read-VarInt $stream
            $body = [byte[]]::new($length)
            $stream.ReadExactly($body)
            $response = [IO.MemoryStream]::new($body)
            if ((Read-VarInt $response) -ne 0) { throw 'Unexpected status packet ID' }
            $jsonBytes = [byte[]]::new((Read-VarInt $response))
            $response.ReadExactly($jsonBytes)
            if ($response.Position -ne $length) { throw 'Unexpected status payload length' }
            $status = [Text.Encoding]::UTF8.GetString($jsonBytes) | ConvertFrom-Json
            if ($status.version.protocol -ne 779 -or $status.players.online -ne 0 -or $status.version.name -ne 'Pingüin 26.4.1') {
                throw 'Unexpected status response'
            }
            $ping = [byte[]](9,1,8,7,6,5,4,3,2,1)
            $pong = [byte[]]::new($ping.Length)
            $stream.Write($ping)
            $stream.ReadExactly($pong)
            if ([Convert]::ToHexString($ping) -ne [Convert]::ToHexString($pong)) { throw 'Pong payload changed' }
        } finally {
            $client.Dispose()
            $idleLogin.Dispose()
        }
    }
    $client = [Net.Sockets.TcpClient]::new('127.0.0.1', $Port)
    try {
        $stream = $client.GetStream()
        $stream.ReadTimeout = 5000
        function Send-Frame([byte[]]$Body) {
            if ($Body.Length -gt 127) { throw 'Probe only supports short outgoing frames' }
            $stream.WriteByte([byte]$Body.Length)
            $stream.Write($Body)
        }
        function Read-Frame {
            $size = Read-VarInt $stream
            if ($size -lt 1 -or $size -gt 1048576) { throw "Invalid frame size $size" }
            $frame = [byte[]]::new($size)
            $stream.ReadExactly($frame)
            return ,$frame
        }
        function Enter-Play {
            $hostBytes = [Text.Encoding]::UTF8.GetBytes('localhost')
            Send-Frame ([byte[]](@(0,139,6,$hostBytes.Length) + $hostBytes + @(($Port -shr 8),($Port -band 255),2)))
            $uuid = [byte[]]::new(16)
            $uuid[15] = 1
            Send-Frame ([byte[]](@(0,4,84,101,115,116) + $uuid))
            $login = Read-Frame
            if ($login.Length -ne 40 -or $login[0] -ne 2 -or $login[16] -ne 1 -or $login[17] -ne 4) { throw 'Unexpected Login Finished packet' }
            Send-Frame ([byte[]](3))
            $packs = Read-Frame
            if ($packs[0] -ne 15) { throw 'Expected known-pack request' }
            $packs[0] = 7
            Send-Frame $packs

            $registries = 0
            for ($i=0; $i -lt 40; $i++) {
                $frame = Read-Frame
                if ($frame[0] -eq 7) { $registries++ }
                if ($frame[0] -eq 3) { break }
            }
            if ($frame[0] -ne 3 -or $registries -lt 2) { throw 'Configuration did not complete' }
            Send-Frame ([byte[]](3))

            $sawPosition = $false
            $chunkCoordinates = [Collections.Generic.HashSet[string]]::new()
            for ($i=0; $i -lt 25; $i++) {
                $frame = Read-Frame
                if ($i -eq 0 -and $frame[0] -ne 51) { throw 'Expected play login' }
                if ($frame[0] -eq 74) {
                    if ($frame.Length -ne 62 -or [Convert]::ToHexString($frame[10..17]) -ne '4050000000000000') {
                        throw 'Unexpected spawn position'
                    }
                    $sawPosition = $true
                }
                if ($frame[0] -eq 47) {
                    if ($chunkCoordinates.Count -eq 0) { Test-ChunkLighting $frame }
                    $key = [Convert]::ToHexString($frame[1..8])
                    if (!$chunkCoordinates.Add($key)) { throw 'Duplicate spawn chunk' }
                }
                if ($frame[0] -eq 12) { break }
            }
            if (!$sawPosition -or $chunkCoordinates.Count -ne 9 -or $frame.Length -ne 2 -or $frame[1] -ne 9) {
                throw 'Spawn batch incomplete'
            }
            Send-Frame ([Convert]::FromHexString('00013FE000000000000040500000000000003FE00000000000000000000000000000'))
        }

        function Confirm-Keepalive {
            $keepalive = Read-Frame
            if ($keepalive.Length -ne 9 -or $keepalive[0] -ne 46) { throw 'Expected play keepalive' }
            $keepalive[0] = 28
            Send-Frame $keepalive
        }

        function Test-BlockUpdate([byte[]]$Position, [byte]$BlockState) {
            $update = Read-Frame
            $expectedUpdate = [byte[]](@(9) + $Position + @($BlockState))
            if ([Convert]::ToHexString($update) -ne [Convert]::ToHexString($expectedUpdate)) {
                throw 'Unexpected block update'
            }
        }

        function Test-BlockReply([byte[]]$Position, [byte]$BlockState, [byte]$Sequence) {
            Test-BlockUpdate $Position $BlockState
            $ack = Read-Frame
            if ($ack.Length -ne 2 -or $ack[0] -ne 5 -or $ack[1] -ne $Sequence) {
                throw "Unexpected block acknowledgement for sequence $Sequence"
            }
        }

        Enter-Play
        Confirm-Keepalive

        # A fragmented handshake must not stall an independent status probe during play.
        $partial = [Net.Sockets.TcpClient]::new('127.0.0.1', $Port)
        try {
            $partial.GetStream().WriteByte(128)
            $probeClient = [Net.Sockets.TcpClient]::new('127.0.0.1', $Port)
            try {
                $probeStream = $probeClient.GetStream()
                $probeStream.ReadTimeout = 1500
                $probeStream.Write([byte[]](8,0,139,6,1,97,($Port -shr 8),($Port -band 255),1,1,0))
                $responseSize = Read-VarInt $probeStream
                if ($responseSize -gt 4096 -or $probeStream.ReadByte() -ne 0) { throw 'Invalid in-game status' }
                $jsonLength = Read-VarInt $probeStream
                if ($jsonLength -gt $responseSize) { throw 'Invalid status JSON length' }
                $data = [byte[]]::new($jsonLength)
                $probeStream.ReadExactly($data)
                $liveStatus = [Text.Encoding]::UTF8.GetString($data) | ConvertFrom-Json
                if ($liveStatus.players.online -ne 1) { throw 'Active session missing from status' }
            } finally { $probeClient.Dispose() }
        } finally { $partial.Dispose() }

        # Break (2,63,0), then place stone on the top face of (2,62,0).
        $target = [Convert]::FromHexString('000000800000003F')
        $clicked = [Convert]::FromHexString('000000800000003E')
        if (Test-Path -LiteralPath $worldFile) { throw 'Expected an empty test world' }
        Send-Frame ([byte[]](@(41,0) + $target + @(1,42)))
        Test-BlockReply $target 0 42
        if (!(Test-Path -LiteralPath $worldFile -PathType Leaf)) { throw 'Block break was not saved' }
        if ([Convert]::ToHexString([IO.File]::ReadAllBytes($worldFile)) -ne '000000800000003F00') {
            throw 'Saved block break is incorrect'
        }

        $client.Dispose()
        Stop-Process -Id $server.Id
        $server.WaitForExit()
        $server.Dispose()
        $server = $null
        $server = Start-Process -FilePath $exe -ArgumentList $Port -WorkingDirectory $work.FullName -WindowStyle Hidden -PassThru
        $client = Connect-TestServer $server
        $stream = $client.GetStream()
        $stream.ReadTimeout = 5000
        Enter-Play
        Test-BlockUpdate $target 0
        Confirm-Keepalive

        $hitOffset = [Convert]::FromHexString('3F0000003F8000003F000000')
        Send-Frame ([byte[]](@(66,0) + $clicked + @(1) + $hitOffset + @(0,0,43)))
        Test-BlockReply $target 1 43
        if ((Get-Item -LiteralPath $worldFile).Length -ne 0) { throw 'Restoring the original block left a saved edit' }

        function Test-ChunkCrossing(
            [byte]$MovementId, [double]$X, [double]$Z, [string]$ExpectedCenter,
            [string[]]$ExpectedLoaded, [string[]]$ExpectedUnloaded
        ) {
            $movement = [byte[]]($MovementId)
            foreach ($coordinate in @($X,64.0,$Z)) {
                $networkBits = [Net.IPAddress]::HostToNetworkOrder([BitConverter]::DoubleToInt64Bits($coordinate))
                $movement += [BitConverter]::GetBytes($networkBits)
            }
            if ($MovementId -eq 31) { $movement += [byte[]]::new(8) }
            $movement += [byte]1
            Send-Frame $movement

            $centerSeen = $false
            $batchStarted = $false
            $batchFinished = $false
            $loaded = [Collections.Generic.HashSet[string]]::new()
            $unloaded = [Collections.Generic.HashSet[string]]::new()
            for ($i=0; $i -lt 25; $i++) {
                $frame = Read-Frame
                switch ($frame[0]) {
                    97 {
                        if ($centerSeen -or [Convert]::ToHexString($frame) -ne $ExpectedCenter) {
                            throw 'Unexpected exploration chunk center'
                        }
                        $centerSeen = $true
                    }
                    39 {
                        if ($frame.Length -ne 9) { throw 'Invalid forget chunk packet' }
                        $coordinates = [Convert]::ToHexString($frame[5..8]) + [Convert]::ToHexString($frame[1..4])
                        if (!$unloaded.Add($coordinates)) { throw 'Duplicate forgotten chunk' }
                    }
                    13 {
                        if ($batchStarted -or $frame.Length -ne 1) { throw 'Invalid exploration batch start' }
                        $batchStarted = $true
                    }
                    47 {
                        if (!$batchStarted -or !$loaded.Add([Convert]::ToHexString($frame[1..8]))) {
                            throw 'Unexpected exploration chunk payload'
                        }
                    }
                    12 {
                        if (!$batchStarted -or $batchFinished -or [Convert]::ToHexString($frame) -ne '0C03') {
                            throw 'Invalid exploration batch finish'
                        }
                        $batchFinished = $true
                    }
                    46 {
                        if ($frame.Length -ne 9) { throw 'Invalid exploration keepalive' }
                        $frame[0] = 28
                        Send-Frame $frame
                    }
                }
                if ($batchFinished -and $centerSeen -and $unloaded.Count -ge 3) { break }
            }
            if (!$batchFinished -or !$centerSeen -or !$loaded.SetEquals([string[]]$expectedLoaded) -or
                !$unloaded.SetEquals([string[]]$expectedUnloaded)) {
                throw "Wrong exploration chunks. Loaded [$($loaded -join ', ')]. Unloaded [$($unloaded -join ', ')]."
            }
        }

        # Move east with position-only, then cross Z=0 with position and rotation.
        Test-ChunkCrossing 30 16.5 0.5 '610100' `
            @('00000002FFFFFFFF','0000000200000000','0000000200000001') `
            @('FFFFFFFFFFFFFFFF','FFFFFFFF00000000','FFFFFFFF00000001')
        Test-ChunkCrossing 31 16.5 -0.5 '6101FFFFFFFF0F' `
            @('00000000FFFFFFFE','00000001FFFFFFFE','00000002FFFFFFFE') `
            @('0000000000000001','0000000100000001','0000000200000001')
        'PASS: 26.4.1 status, malformed frame rejection, login, configuration, spawn, lighting, block edits, exploration, keepalive'
    } finally { $client.Dispose() }
} finally {
    if ($server) {
        if (!$server.HasExited) { Stop-Process -Id $server.Id }
        $server.WaitForExit()
        $server.Dispose()
    }
    if (Test-Path -LiteralPath $worldFile -PathType Leaf) { Remove-Item -LiteralPath $worldFile }
    $work.Delete()
}
