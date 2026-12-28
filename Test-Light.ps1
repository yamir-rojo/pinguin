#Requires -Version 7.2
[CmdletBinding()]
param(
    [ValidateRange(1,65535)]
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

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-light-')
$config = $work.CreateSubdirectory('config')
$settings = Join-Path $config.FullName 'server.conf'
$world = Join-Path $work.FullName "pinguin-$Port-terrain1-survival.world"
$pending = @{}
$server = $null
$client = $null

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Read-LightMask([byte[]]$Payload, [ref]$Offset) {
    $length = [PinguinTests.WireClient]::ReadVarInt($Payload, $Offset)
    if ($length -lt 0 -or $length -gt 4 -or $Offset.Value + $length -gt $Payload.Length) {
        throw 'Unexpected light mask length'
    }
    [long]$mask = 0
    for ($i=0; $i -lt $length; $i++) {
        $mask = $mask -bor ([long]$Payload[$Offset.Value] -shl (8*$i))
        $Offset.Value++
    }
    if ($mask -gt 0x3FFFFFF) { throw 'Light mask exceeds 26 sections' }
    return $mask
}

function Test-TorchLight([byte[]]$Payload, [int]$ExpectedLevel) {
    [int]$offset = 0
    $x = [PinguinTests.WireClient]::ReadVarInt($Payload, [ref]$offset)
    $z = [PinguinTests.WireClient]::ReadVarInt($Payload, [ref]$offset)
    if ($x -ne 0 -or $z -ne 0) { return $false }

    $sky = Read-LightMask $Payload ([ref]$offset)
    $block = Read-LightMask $Payload ([ref]$offset)
    $emptySky = Read-LightMask $Payload ([ref]$offset)
    $emptyBlock = Read-LightMask $Payload ([ref]$offset)
    $skyLayers = [PinguinTests.WireClient]::ReadVarInt($Payload, [ref]$offset)
    $blockLayers = [PinguinTests.WireClient]::ReadVarInt($Payload, [ref]$offset)
    if ($sky -ne 0 -or $emptySky -ne 0 -or $skyLayers -ne 0 -or
        ($block -band $emptyBlock) -ne 0 -or ($block -bor $emptyBlock) -ne 0x3FFFFFF) {
        throw 'Unexpected masks in a block-only light update'
    }

    $level = 0
    $neighbor = 0
    $layersSeen = 0
    for ($section=0; $section -lt 26; $section++) {
        if (($block -band (1 -shl $section)) -eq 0) { continue }
        $length = [PinguinTests.WireClient]::ReadVarInt($Payload, [ref]$offset)
        if ($length -ne 2048 -or ($offset + $length) -gt $Payload.Length) {
            throw 'Invalid block light section data'
        }
        if ($section -eq 9) {
            # The light sections start at Y=-80. Torch at (1,67,0) and its east neighbor.
            $level = ($Payload[$offset+384] -shr 4) -band 15
            $neighbor = $Payload[$offset+385] -band 15
        }
        $offset += $length
        $layersSeen++
    }
    if ($blockLayers -ne $layersSeen -or $offset -ne $Payload.Length) {
        throw 'Block light layer count and masks disagree'
    }
    $torchMask = 1 -shl 9
    if ($ExpectedLevel -eq 0) {
        return $level -eq 0 -and $neighbor -eq 0 -and ($emptyBlock -band $torchMask) -ne 0
    }
    return ($block -band $torchMask) -ne 0 -and $level -eq $ExpectedLevel -and $neighbor -eq ($ExpectedLevel - 1)
}

function Assert-TorchChange([string]$Position, [int]$State, [int]$Level, [int]$Item, [int]$Count) {
    $blockSeen = $false
    $lightSeen = $false
    $bagSeen = $false
    $timer = [Diagnostics.Stopwatch]::StartNew()
    for ($i=0; $i -lt 128; $i++) {
        $remaining = [TimeSpan]::FromSeconds(8) - $timer.Elapsed
        if ($remaining -le [TimeSpan]::Zero) { break }
        try { $packet = $client.ReadAsync().WaitAsync($remaining).GetAwaiter().GetResult() }
        catch { throw "While waiting for torch state $State, light $Level. $($_.Exception.GetBaseException().Message)" }

        if ($packet.Id -eq 9 -and $packet.Payload.Length -ge 9 -and
            [Convert]::ToHexString($packet.Payload[0..7]) -eq $Position) {
            [int]$offset = 8
            $actual = [PinguinTests.WireClient]::ReadVarInt($packet.Payload, [ref]$offset)
            if ($offset -ne $packet.Payload.Length) { throw 'Trailing bytes in torch block update' }
            if ($actual -eq $State) { $blockSeen = $true }
        }
        if ($packet.Id -eq 50 -and (Test-TorchLight $packet.Payload $Level)) { $lightSeen = $true }
        if ($packet.Id -eq 19) {
            if (!$pending.ContainsKey($client)) { $pending[$client] = [Collections.Generic.List[object]]::new() }
            $pending[$client].Add($packet)
            Assert-Bag $client $Item $Count 'torch placement or recovery'
            $bagSeen = $true
        }
        if ($blockSeen -and $lightSeen -and $bagSeen) { return }
    }
    throw "Missing torch update for state $State and light $Level. Block=$blockSeen, light=$lightSeen, inventory=$bagSeen"
}

try {
    [IO.File]::WriteAllLines($settings, [string[]]@(
        "port=$Port", 'generator=procedural', 'seed=12345', 'sea_level=63',
        'generate_vegetation=false', 'gamemode=survival'
    ))
    $server = Start-SurvivalServer
    $client = Connect-Survival 'PingLight' ([Guid]::NewGuid())
    Assert-Bag $client 0 0 'empty initial inventory'
    $server.Process.StandardInput.WriteLine('give PingLight torch 1')
    Assert-Bag $client 407 1 'one torch'

    $position = '0000004000000043' # (1, 67, 0)
    $ground = '0000004000000042'   # (1, 66, 0)
    $use = [byte[]](@(0) + [Convert]::FromHexString($ground) + @(1) +
        [Convert]::FromHexString('3F0000003F8000003F000000') + @(0,0,90))
    Write-SurvivalPacket $client 66 $use
    Assert-TorchChange $position 4926 14 0 0
    'PASS: torch placement consumes the item and sends block light 14 at its source, 13 next to it'

    Write-SurvivalPacket $client 41 ([byte[]](@(0) + [Convert]::FromHexString($position) + @(1,91)))
    Assert-TorchChange $position 0 0 407 1
    'PASS: one start-dig instantly recovers the torch and clears block light'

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
    foreach ($path in $settings,$world) {
        if (Test-Path -LiteralPath $path -PathType Leaf) { Remove-Item -LiteralPath $path }
    }
    $config.Delete()
    $work.Delete()
}
