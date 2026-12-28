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

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-rules-')
$config = $work.CreateSubdirectory('config')
$settings = Join-Path $config.FullName 'server.conf'
$world = Join-Path $work.FullName "pinguin-$Port-terrain1-survival.world"
$server = $null
$client = $null
$inbox = [Collections.Generic.List[object]]::new()

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Read-RulePacket([int]$Id, [string]$Step) {
    for ($i=0; $i -lt $inbox.Count; $i++) {
        if ($inbox[$i].Id -ne $Id) { continue }
        $payload = $inbox[$i].Payload
        $inbox.RemoveAt($i)
        return ,$payload
    }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    for ($i=0; $i -lt 256; $i++) {
        $remaining = [TimeSpan]::FromSeconds(8) - $timer.Elapsed
        if ($remaining -le [TimeSpan]::Zero) { break }
        try { $packet = $client.ReadAsync().WaitAsync($remaining).GetAwaiter().GetResult() }
        catch { throw "While waiting for $Step (packet ${Id}). $($_.Exception.GetBaseException().Message)" }
        if ($packet.Id -eq $Id) { return ,$packet.Payload }
        if ($packet.Id -in 40,74,107,116) { $inbox.Add($packet) }
    }
    throw "Missing $Step (packet $Id)"
}

function Wait-FrozenClock([int]$Time = -1) {
    for ($i=0; $i -lt 12; $i++) {
        [byte[]]$data = Read-RulePacket 116 'clock update'
        if ($data.Length -lt 19) { throw 'Truncated clock update' }
        $ticks = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt64($data,0))
        [int]$offset = 8
        $clocks = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
        $clock = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
        $elapsed = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
        if ($clocks -ne 1 -or $clock -ne 0 -or ($data.Length - $offset) -ne 8) {
            throw 'Unexpected clock update fields'
        }
        $rate = [Convert]::ToHexString($data[($offset+4)..($offset+7)])
        if ($rate -eq '00000000' -and ($Time -lt 0 -or $elapsed -eq $Time)) { return $ticks }
    }
    throw "Missing frozen clock at time $Time"
}

function Wait-Rain([bool]$Raining) {
    $expected = if ($Raining) { '073F800000' } else { '0700000000' }
    for ($i=0; $i -lt 12; $i++) {
        [byte[]]$data = Read-RulePacket 40 'rain transition'
        if ([Convert]::ToHexString($data) -eq $expected) { return }
    }
    throw "Missing rain transition to $Raining"
}

function Invoke-RuleFall {
    $server.Process.StandardInput.WriteLine('teleport PingRules 4 73 0')
    [byte[]]$data = Read-RulePacket 74 'teleport above landing'
    [int]$offset = 0
    $teleport = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
    if ($teleport -le 0 -or $data.Length -ne $offset + 60 -or
        [Convert]::ToHexString($data[$offset..($offset+23)]) -ne '401200000000000040524000000000003FE0000000000000') {
        throw 'Expected teleport to (4.5,73,0.5)'
    }
    # The wire client acknowledges the teleport before returning it.
    Write-SurvivalPacket $client 30 ([Convert]::FromHexString('401200000000000040518000000000003FE000000000000000'))
    Write-SurvivalPacket $client 30 ([Convert]::FromHexString('40120000000000004050C000000000003FE000000000000001'))
}

function Read-RuleHealth([byte[]]$Data) {
    if ($Data.Length -lt 9) { throw 'Truncated health update' }
    $bits = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($Data,0))
    return [BitConverter]::Int32BitsToSingle($bits)
}

function Assert-NoHealthChange([single]$Expected, [string]$Step) {
    for ($i=$inbox.Count-1; $i -ge 0; $i--) {
        if ($inbox[$i].Id -ne 107) { continue }
        $actual = Read-RuleHealth $inbox[$i].Payload
        $inbox.RemoveAt($i)
        if ($actual -ne $Expected) { throw "Unexpected health $actual for $Step" }
    }
}

try {
    [IO.File]::WriteAllLines($settings, [string[]]@(
        "port=$Port", 'generator=procedural', 'seed=12345', 'sea_level=63',
        'generate_vegetation=false', 'gamemode=survival', 'daylight_cycle=true'
    ))
    $identity = [Guid]::NewGuid()
    $server = Start-SurvivalServer
    $client = Connect-Survival 'PingRules' $identity
    if ((Read-RuleHealth (Read-RulePacket 107 'initial health')) -ne 20) { throw 'Wrong health at spawn' }
    $server.Process.StandardInput.WriteLine('gamerule doDaylightCycle false')
    [void](Wait-FrozenClock)
    $server.Process.StandardInput.WriteLine('time 1200')
    [void](Wait-FrozenClock 1200)
    $server.Process.StandardInput.WriteLine('gamerule fallDamage false')
    $server.Process.StandardInput.WriteLine('gamerule naturalRegeneration false')
    $server.Process.StandardInput.WriteLine('weather rain 2')
    Wait-Rain $true
    $rainAge = [Diagnostics.Stopwatch]::StartNew()
    Wait-Rain $false
    if ($rainAge.Elapsed.TotalSeconds -lt 1.25) { throw 'Two-second rain cleared too early' }
    'PASS: world clock froze at 1200 and two-second rain started and ended'

    Stop-SurvivalServer $server
    $server = $null
    $client.Dispose()
    $client = $null
    if (!(Test-Path -LiteralPath $world -PathType Leaf)) { throw 'Missing rules save' }
    $inbox.Clear()

    $server = Start-SurvivalServer
    $client = Connect-Survival 'PingRules' $identity
    if ((Read-RuleHealth (Read-RulePacket 107 'restart health')) -ne 20) { throw 'Wrong health after restart' }
    [void](Wait-FrozenClock 1200)
    Invoke-RuleFall
    # Allow the movement read to run before the console requests its clock barrier.
    Start-Sleep -Milliseconds 200
    $server.Process.StandardInput.WriteLine('time 1201')
    [void](Wait-FrozenClock 1201)
    Assert-NoHealthChange 20 'fall damage disabled after restart'
    'PASS: the persisted daylight and fall-damage rules survived restart'

    $server.Process.StandardInput.WriteLine('gamerule fallDamage true')
    $server.Process.StandardInput.WriteLine('time 1202')
    [void](Wait-FrozenClock 1202)
    Assert-NoHealthChange 20 'before the enabled fall'
    Invoke-RuleFall
    for ($i=0; $i -lt 3; $i++) {
        $health = Read-RuleHealth (Read-RulePacket 107 'health after enabling fall damage')
        if ($health -ne 20) { break }
    }
    if ($health -ne 17) { throw "Expected three points of fall damage, got health $health" }

    $server.Process.StandardInput.WriteLine('time 1203')
    $start = Wait-FrozenClock 1203
    for ($i=0; $i -lt 3; $i++) {
        $now = Wait-FrozenClock 1203
        Assert-NoHealthChange 17 'natural regeneration disabled'
        if ($now - $start -ge 90) { break }
    }
    if ($now - $start -lt 90) { throw 'The regeneration observation was shorter than 90 ticks' }
    'PASS: enabled fall damage dealt three points, and disabled natural regeneration prevented healing'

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
