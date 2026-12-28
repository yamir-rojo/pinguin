#Requires -Version 7.2
[CmdletBinding()]
param(
    [ValidateRange(1,65535)]
    [int]$Port,
    [string]$ServerPath = (Join-Path $PSScriptRoot 'Pinguin.exe'),
    [ValidateRange(1,30)]
    [int]$TimeoutSeconds = 14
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

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-water-')
$config = $work.CreateSubdirectory('config')
$settings = Join-Path $config.FullName 'server.conf'
$world = Join-Path $work.FullName "pinguin-$Port-terrain1-survival.world"
$pending = @{}
$server = $null
$first = $null
$second = $null

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Connect-WaterObserver([Guid]$Identity) {
    $client = [PinguinTests.WireClient]::OpenAsync('127.0.0.1', $Port, 778).GetAwaiter().GetResult()
    try {
        [void]$client.LoginAsync('PingWaterB', $Identity).GetAwaiter().GetResult()
        return $client
    } catch {
        $client.Dispose()
        throw
    }
}

function Use-WaterBucket($Client, [int]$Sequence, [single]$Pitch) {
    $pitchBits = [BitConverter]::SingleToInt32Bits($Pitch)
    $pitchBytes = [BitConverter]::GetBytes([Net.IPAddress]::HostToNetworkOrder($pitchBits))
    $request = [byte[]](@(0) + [PinguinTests.WireClient]::VarInt($Sequence) + @(0,0,0,0) + $pitchBytes)
    Write-SurvivalPacket $Client 67 $request
}

function Match-WaterUpdate([byte[]]$Payload, [hashtable]$Waiting, [hashtable]$Seen) {
    if ($Payload.Length -lt 9) { throw 'Truncated water block update' }
    $position = [Convert]::ToHexString($Payload[0..7])
    if (!$Waiting.ContainsKey($position)) { return }
    [int]$offset = 8
    $state = [PinguinTests.WireClient]::ReadVarInt($Payload, [ref]$offset)
    if ($offset -ne $Payload.Length) { throw 'Trailing bytes in water block update' }
    $Seen[$position] = $state
    if ($state -eq $Waiting[$position]) { $Waiting.Remove($position) }
}

function Wait-WaterUpdates($Client, [hashtable]$Expected, [string]$Step) {
    $waiting = $Expected.Clone()
    $seen = @{}
    if (!$pending.ContainsKey($Client)) { $pending[$Client] = [Collections.Generic.List[object]]::new() }
    $inbox = $pending[$Client]
    for ($i=0; $i -lt $inbox.Count -and $waiting.Count; ) {
        if ($inbox[$i].Id -ne 9) { $i++; continue }
        Match-WaterUpdate $inbox[$i].Payload $waiting $seen
        $inbox.RemoveAt($i)
    }

    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($waiting.Count) {
        $remaining = $TimeoutSeconds - $timer.Elapsed.TotalSeconds
        if ($remaining -le 0) { break }
        try {
            $packet = $Client.ReadAsync().WaitAsync([TimeSpan]::FromSeconds($remaining)).GetAwaiter().GetResult()
        } catch {
            $cause = $_.Exception.GetBaseException()
            if ($cause -is [TimeoutException]) { break }
            throw "While waiting for $Step. $($cause.Message)"
        }
        if ($packet.Id -eq 9) { Match-WaterUpdate $packet.Payload $waiting $seen }
        elseif ($packet.Id -eq 19) { $inbox.Add($packet) }
    }
    if ($waiting.Count) {
        $missing = $waiting.Keys | Sort-Object | ForEach-Object {
            $actual = if ($seen.ContainsKey($_)) { $seen[$_] } else { 'no update' }
            "$_ expected $($waiting[$_]), observed $actual"
        }
        throw "Timeout during $Step. $($missing -join '. ')"
    }
}

try {
    [IO.File]::WriteAllLines($settings, [string[]]@(
        "port=$Port", 'generator=procedural', 'seed=12345', 'sea_level=63', 'gamemode=survival'
    ))
    $firstIdentity = [Guid]::NewGuid()
    $secondIdentity = [Guid]::NewGuid()
    $server = Start-SurvivalServer
    $first = Connect-Survival 'PingWaterA' $firstIdentity
    $second = Connect-WaterObserver $secondIdentity
    Assert-Bag $first 0 0 'initial 779 inventory'
    Assert-Bag $second 0 0 'initial 778 inventory'

    $server.Process.StandardInput.WriteLine('give PingWaterA water_bucket 1')
    Assert-Bag $first 1152 1 'filled bucket granted'
    Use-WaterBucket $first 81 45
    Assert-Bag $first 1151 1 'placing the source returns an empty bucket'
    $water = @{
        '0000000000002043' = 89 # Source at (0, 67, 2).
        '0000004000002043' = 90 # Flow at (1, 67, 2).
    }
    Wait-WaterUpdates $first $water 'source and lateral flow for 779 player'
    Wait-WaterUpdates $second $water 'source and lateral flow for 778 observer'
    'PASS: placing a source consumes a filled bucket and both clients see the flow'

    $first.Dispose()
    $first = $null
    $second.Dispose()
    $second = $null
    Stop-SurvivalServer $server
    $server = $null
    if (!(Test-Path -LiteralPath $world -PathType Leaf)) { throw 'Missing saved world after water placement' }

    $server = Start-SurvivalServer
    $first = Connect-Survival 'PingWaterA' $firstIdentity
    $second = Connect-WaterObserver $secondIdentity
    Assert-Bag $first 1151 1 'empty bucket persisted across restart'
    Assert-Bag $second 0 0 'observer inventory stays independent'
    Use-WaterBucket $first 82 22
    Assert-Bag $first 1152 1 'collecting the persisted source fills the bucket'
    $drained = @{
        '0000000000002043' = 0
        '0000004000002043' = 0
    }
    Wait-WaterUpdates $first $drained 'drain source and lateral flow for 779 player'
    Wait-WaterUpdates $second $drained 'drain source and lateral flow for 778 observer'
    'PASS: restarted world retained the water and bucket, and both clients saw drainage after collection'

    $first.Dispose()
    $first = $null
    $second.Dispose()
    $second = $null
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
    if ($first) { $first.Dispose() }
    if ($second) { $second.Dispose() }
    if ($server) { $server.Process.Dispose() }
    foreach ($path in $settings,$world) {
        if (Test-Path -LiteralPath $path -PathType Leaf) { Remove-Item -LiteralPath $path }
    }
    $config.Delete()
    $work.Delete()
}
