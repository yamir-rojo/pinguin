#Requires -Version 7.2
[CmdletBinding()]
param(
    [ValidateRange(1,65535)][int]$Port,
    [string]$ServerPath = (Join-Path $PSScriptRoot 'Pinguin.exe')
)

$ErrorActionPreference = 'Stop'
$exe = (Resolve-Path -LiteralPath $ServerPath).Path
if (!('PinguinTests.WireClient' -as [type])) {
    Add-Type -Path (Join-Path $PSScriptRoot 'tests/WireClient.cs')
}
if (!$PSBoundParameters.ContainsKey('Port')) {
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    try {
        $listener.Start()
        $Port = $listener.LocalEndpoint.Port
    } finally { $listener.Stop() }
}

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Connect-SkyClient([int]$Protocol) {
    for ($i=0; $i -lt 80; $i++) {
        if ($server.Process.HasExited) { throw 'Sky light test server failed during startup' }
        try {
            $client = [PinguinTests.WireClient]::OpenAsync('127.0.0.1', $Port, $Protocol).GetAwaiter().GetResult()
        } catch [Net.Sockets.SocketException] {
            Start-Sleep -Milliseconds 25
            continue
        }
        try {
            $client.CaptureChunks = $true
            [void]$client.LoginAsync('PingSkyLight', $identity).GetAwaiter().GetResult()
            return $client
        } catch {
            $client.Dispose()
            throw
        }
    }
    throw 'Sky light test server did not listen'
}

function Read-SkyMask([byte[]]$Payload, [ref]$Offset) {
    $length = [PinguinTests.WireClient]::ReadVarInt($Payload, $Offset)
    if ($length -lt 0 -or $length -gt 4 -or $Offset.Value + $length -gt $Payload.Length) {
        throw 'Invalid light mask length'
    }
    [int]$mask = 0
    for ($i=0; $i -lt $length; $i++) {
        $mask = $mask -bor ([int]$Payload[$Offset.Value] -shl (8*$i))
        $Offset.Value++
    }
    if ($mask -gt 0x3FFFFFF) { throw 'Invalid light mask bits' }
    return $mask
}

function Read-SkySample([byte[]]$Payload, [int]$Offset, [int]$X, [int]$Y, [int]$Z, [switch]$Update) {
    $sky = Read-SkyMask $Payload ([ref]$Offset)
    $block = Read-SkyMask $Payload ([ref]$Offset)
    $emptySky = Read-SkyMask $Payload ([ref]$Offset)
    $emptyBlock = Read-SkyMask $Payload ([ref]$Offset)
    if (($sky -band $emptySky) -ne 0 -or ($sky -bor $emptySky) -ne 0x3FFFFFF) {
        throw 'Sky mask fails to cover all sections exactly once'
    }
    if ($Update -and ($block -ne 0 -or $emptyBlock -ne 0)) {
        throw 'Sky-only update also changed block light'
    }
    $count = [PinguinTests.WireClient]::ReadVarInt($Payload, [ref]$Offset)
    $sample = 0
    $layers = 0
    $target = ($Y+80) -shr 4
    for ($section=0; $section -lt 26; $section++) {
        if (($sky -band (1 -shl $section)) -eq 0) { continue }
        $length = [PinguinTests.WireClient]::ReadVarInt($Payload, [ref]$Offset)
        if ($length -ne 2048 -or $Offset + $length -gt $Payload.Length) { throw 'Invalid sky nibble layer' }
        if ($section -eq $target) {
            $cell = (($Y -band 15)*256) + (($Z -band 15)*16) + ($X -band 15)
            $sample = ($Payload[$Offset + ($cell -shr 1)] -shr (($cell -band 1)*4)) -band 15
        }
        $Offset += $length
        $layers++
    }
    if ($count -ne $layers) { throw 'Sky layer count differs from mask' }
    if ($Update) {
        $blockLayers = [PinguinTests.WireClient]::ReadVarInt($Payload, [ref]$Offset)
        if ($blockLayers -ne 0 -or $Offset -ne $Payload.Length) { throw 'Invalid sky update tail' }
    }
    return $sample
}

function Assert-SpawnSky([int]$X, [int]$Expected) {
    $cx = $X -shr 4
    foreach ($data in $client.SpawnChunks) {
        $xCoord = [System.Buffers.Binary.BinaryPrimitives]::ReadInt32BigEndian([byte[]]$data[0..3])
        $zCoord = [System.Buffers.Binary.BinaryPrimitives]::ReadInt32BigEndian([byte[]]$data[4..7])
        if ($xCoord -ne $cx -or $zCoord -ne 0) { continue }
        [int]$i = 8
        $maps = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$i)
        if ($maps -ne 2) { throw 'Wrong heightmap count' }
        for ($map=0; $map -lt $maps; $map++) {
            [void][PinguinTests.WireClient]::ReadVarInt($data, [ref]$i)
            $words = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$i)
            if ($words -ne 37) { throw 'Wrong heightmap size' }
            $i += 8*$words
        }
        $length = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$i)
        $i += $length
        $entities = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$i)
        if ($entities -ne 0) { throw 'Unexpected block entities in sky fixture' }
        $actual = Read-SkySample $data $i $X 67 1
        if ($actual -ne $Expected) {
            throw "Chunk at X=$cx supplied sky light $actual at ($X,67,1), expected $Expected"
        }
        return
    }
    throw "Missing initial chunk ($cx,0)"
}

function Assert-SkyUpdate([int]$X, [int]$Expected) {
    $cx = $X -shr 4
    for ($k=0; $k -lt 32; $k++) {
        [byte[]]$data = Read-SurvivalPacket $client 50 'sky light from opaque edit'
        [int]$i = 0
        $xCoord = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$i)
        $zCoord = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$i)
        if ($xCoord -ne $cx -or $zCoord -ne 0 -or $data[$i] -eq 0) { continue }
        $actual = Read-SkySample $data $i $X 67 1 -Update
        if ($actual -ne $Expected) {
            throw "Sky after edit $actual at ($X,67,1), expected $Expected"
        }
        return
    }
    throw "Missing sky update for ($cx,0)"
}

function Place-SkyStone([string]$Against, [string]$Target, [byte]$Face, [byte]$Sequence) {
    $hit = if ($Face -eq 1) { '3F0000003F8000003F000000' } else { '000000003F0000003F000000' }
    $request = [byte[]](@(0) + [Convert]::FromHexString($Against) + @($Face) +
        [Convert]::FromHexString($hit) + @(0,0,$Sequence))
    Write-SurvivalPacket $client 66 $request
    Assert-Block $client $Target 1 'opaque stone placed'
}

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-sky-light-')
$config = $work.CreateSubdirectory('config')
$pending = @{}
$server = $null
$client = $null
$identity = [Guid]::NewGuid()

try {
    [IO.File]::WriteAllLines((Join-Path $config.FullName 'server.conf'), [string[]]@(
        "port=$Port", 'generator=procedural', 'seed=12345', 'sea_level=63',
        'generate_vegetation=false', 'gamemode=creative'
    ))
    $server = Start-SurvivalServer
    $client = Connect-SkyClient 779
    Assert-SpawnSky 0 15
    Assert-SpawnSky -1 15

    $base = '0000004000001042'    # (1,66,1)
    $post = '0000004000001043'    # (1,67,1)
    $top = '0000004000001044'     # (1,68,1)
    $roof = '0000000000001044'    # (0,68,1)
    $westRoof = 'FFFFFFC000001044' # (-1,68,1)
    Place-SkyStone $base $post 1 90
    Assert-SkyUpdate 0 15
    Place-SkyStone $post $top 1 91
    Assert-SkyUpdate 0 15
    Place-SkyStone $top $roof 4 92
    Assert-SkyUpdate 0 14
    Place-SkyStone $roof $westRoof 4 93
    Assert-SkyUpdate -1 14
    'PASS: an opaque roof sends sky light 14 into its shadow, including across a negative chunk boundary'

    $client.Dispose()
    $client = $null
    Stop-SurvivalServer $server
    $server = $null
    $pending.Clear()

    $server = Start-SurvivalServer
    $client = Connect-SkyClient 778
    Assert-SpawnSky 0 14
    Assert-SpawnSky -1 14
    foreach ($roofPiece in @(
        @{ Position = $roof; Sample = 0; Sequence = 94 }
        @{ Position = $westRoof; Sample = -1; Sequence = 95 }
    )) {
        Write-SurvivalPacket $client 41 ([byte[]](@(0) + [Convert]::FromHexString($roofPiece.Position) + @(1,$roofPiece.Sequence)))
        Assert-Block $client $roofPiece.Position 0 'opaque stone removed'
        Assert-SkyUpdate $roofPiece.Sample 15
    }
    'PASS: 778 received the same shadows after restart and removing the roof restored direct sky light 15'
    $client.Dispose()
    $client = $null
    Stop-SurvivalServer $server
    $server = $null
} catch {
    if ($server) {
        if (!$server.Process.HasExited) {
            $server.Process.Kill()
            $server.Process.WaitForExit()
        }
        $errorLog = $server.Errors.GetAwaiter().GetResult()
        if ($errorLog) { Write-Warning $errorLog.TrimEnd() }
        Write-Verbose $server.Output.GetAwaiter().GetResult().TrimEnd()
    }
    throw
} finally {
    if ($client) { $client.Dispose() }
    if ($server) { $server.Process.Dispose() }
    $temp = (Resolve-Path -LiteralPath ([IO.Path]::GetTempPath())).Path.TrimEnd('\','/')
    if ($work.Parent.FullName.TrimEnd('\','/') -eq $temp -and $work.Name.StartsWith('pinguin-sky-light-')) {
        $work.Delete($true)
    }
}
