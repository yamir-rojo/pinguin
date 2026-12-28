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

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-lava-')
$config = $work.CreateSubdirectory('config')
$settings = Join-Path $config.FullName 'server.conf'
$world = Join-Path $work.FullName "pinguin-$Port-terrain1-survival.world"
$pending = @{}
$server = $null
$actor = $null
$observer = $null

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Connect-LavaObserver {
    $client = [PinguinTests.WireClient]::OpenAsync('127.0.0.1', $Port, 778).GetAwaiter().GetResult()
    try {
        [void]$client.LoginAsync('PingLavaB', [Guid]::NewGuid()).GetAwaiter().GetResult()
        return $client
    } catch {
        $client.Dispose()
        throw
    }
}

function Use-FluidBucket($Client, [int]$Sequence, [single]$Pitch) {
    $pitchBits = [Net.IPAddress]::HostToNetworkOrder([BitConverter]::SingleToInt32Bits($Pitch))
    $request = [byte[]](@(0) + [PinguinTests.WireClient]::VarInt($Sequence) + @(0,0,0,0) +
        [BitConverter]::GetBytes($pitchBits))
    Write-SurvivalPacket $Client 67 $request
}

function Match-LiquidUpdate([byte[]]$Payload, [hashtable]$Waiting, [hashtable]$Seen) {
    if ($Payload.Length -lt 9) { throw 'Truncated liquid block update' }
    $position = [Convert]::ToHexString($Payload[0..7])
    if (!$Waiting.ContainsKey($position)) { return }
    [int]$offset = 8
    $state = [PinguinTests.WireClient]::ReadVarInt($Payload, [ref]$offset)
    if ($offset -ne $Payload.Length) { throw 'Trailing bytes in liquid block update' }
    $Seen[$position] = $state
    if ($state -eq $Waiting[$position]) { $Waiting.Remove($position) }
}

function Assert-LiquidUpdates($Client, [hashtable]$Expected, [string]$Step) {
    $waiting = $Expected.Clone()
    $seen = @{}
    if (!$pending.ContainsKey($Client)) { $pending[$Client] = [Collections.Generic.List[object]]::new() }
    $inbox = $pending[$Client]
    for ($i=0; $i -lt $inbox.Count -and $waiting.Count; ) {
        if ($inbox[$i].Id -ne 9) { $i++; continue }
        Match-LiquidUpdate $inbox[$i].Payload $waiting $seen
        $inbox.RemoveAt($i)
    }

    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($waiting.Count) {
        $remaining = [TimeSpan]::FromSeconds(12) - $timer.Elapsed
        if ($remaining -le [TimeSpan]::Zero) { break }
        try { $packet = $Client.ReadAsync().WaitAsync($remaining).GetAwaiter().GetResult() }
        catch {
            $cause = $_.Exception.GetBaseException()
            if ($cause -is [TimeoutException]) { break }
            throw "While waiting for $Step. $($cause.Message)"
        }
        if ($packet.Id -eq 9) { Match-LiquidUpdate $packet.Payload $waiting $seen }
        if ($packet.Id -in 19,107) { $inbox.Add($packet) }
    }
    if ($waiting.Count) {
        $missing = $waiting.Keys | Sort-Object | ForEach-Object {
            $actual = if ($seen.ContainsKey($_)) { $seen[$_] } else { 'no update' }
            "$_ expected $($waiting[$_]), observed $actual"
        }
        throw "Timeout during $Step. $($missing -join '. ')"
    }
}

function Assert-LavaDamage($Client) {
    # Enter the observed lateral lava block at (1,67,2).
    $inside = [Convert]::FromHexString('3FF80000000000004050C00000000000400400000000000001')
    Write-SurvivalPacket $Client 30 $inside
    for ($i=0; $i -lt 16; $i++) {
        [byte[]]$data = Read-SurvivalPacket $Client 107 'health while touching flowing lava'
        if ($data.Length -lt 9) { throw 'Truncated health update' }
        $bits = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($data,0))
        $health = [BitConverter]::Int32BitsToSingle($bits)
        if ($health -lt 20) {
            if ($health -ne 16) { throw "Expected the first lava hit to deal four damage. Health $health." }
            $outside = [Convert]::FromHexString('3FE00000000000004050C000000000003FE000000000000001')
            Write-SurvivalPacket $Client 30 $outside
            return
        }
    }
    throw 'Flowing lava did not damage the observer'
}

try {
    [IO.File]::WriteAllLines($settings, [string[]]@(
        "port=$Port", 'generator=procedural', 'seed=12345', 'sea_level=63',
        'generate_vegetation=false', 'gamemode=survival'
    ))
    $server = Start-SurvivalServer
    $actor = Connect-Survival 'PingLavaA' ([Guid]::NewGuid())
    $observer = Connect-LavaObserver
    Assert-Bag $actor 0 0 'initial 779 inventory'
    Assert-Bag $observer 0 0 'initial 778 inventory'

    $server.Process.StandardInput.WriteLine('give PingLavaA lava_bucket 1')
    Assert-Bag $actor 1153 1 'granted lava bucket'
    Use-FluidBucket $actor 90 45
    Assert-Bag $actor 1151 1 'empty bucket after placing lava'
    $lava = @{
        '0000000000002043' = 105 # Source (0,67,2).
        '0000004000002043' = 106 # Lateral flow (1,67,2).
    }
    Assert-LiquidUpdates $actor $lava '779 source and lateral lava flow'
    Assert-LiquidUpdates $observer $lava '778 source and lateral lava flow'
    'PASS: a lava bucket creates a source and lateral flow seen by both clients'

    Assert-LavaDamage $observer
    'PASS: stepping into the lateral lava flow deals four damage'

    $server.Process.StandardInput.WriteLine('clear PingLavaA')
    Assert-Bag $actor 0 0 'cleared inventory before water'
    $server.Process.StandardInput.WriteLine('give PingLavaA water_bucket 1')
    Assert-Bag $actor 1152 1 'granted water bucket'
    Use-FluidBucket $actor 91 60
    Assert-Bag $actor 1151 1 'empty bucket after placing water'
    $solidified = @{
        '0000000000001043' = 89   # Water source (0,67,1).
        '0000000000002043' = 4925 # Obsidian at the former lava source.
    }
    Assert-LiquidUpdates $actor $solidified '779 water and obsidian'
    Assert-LiquidUpdates $observer $solidified '778 water and obsidian'
    'PASS: adjacent water converts the lava source to obsidian on both clients'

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
    if ($actor) { $actor.Dispose() }
    if ($observer) { $observer.Dispose() }
    if ($server) { $server.Process.Dispose() }
    foreach ($path in $settings,$world) {
        if (Test-Path -LiteralPath $path -PathType Leaf) { Remove-Item -LiteralPath $path }
    }
    $config.Delete()
    $work.Delete()
}
